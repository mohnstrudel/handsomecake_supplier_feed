require "rails_helper"

# What a new edition of the shop changes for the listings that use its word
# (#99; docs/IMPORT.md, "Option words without an entry"): the owner creates
# the entry in Shopify, the entries are read again, and the next run of the
# step reads the word by code.
RSpec.describe "An edition the owner added for an option word" do
  let(:supplier) { create(:fnc_supplier) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B Combo Regular Deluxe Exclusive], colours: %w[Red Blue], scales: %w[1:6 1:4])
  end

  # readings: what the model reads in a value ({ text => answer }).
  def prepared(*values, readings: {})
    stub_openai_pipeline("variant_options" => ->(body) { openai_variant_options(body, readings, {}) })
    product = supplier_listing(
      supplier: supplier, original_title: "Some Studio 1:6 Messmer", franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Some Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day",
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
    prepare(product).prepared
  end

  def again(prepared) = prepare(prepared.supplier_product).prepared
  def editions(prepared) = prepared.variants.reload.map(&:edition)
  def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id)).due_step
  def questions = openai_requests.count { |body| openai_schema(body) == "variant_options" }
  def add(*names) = store_shop_values(editions: names)

  it "takes the place of the letters and of the gap where every word of the option is an entry now, by code, and makes the step due" do
    lettered = prepared("Anime ver.", "Realistic ver.")
    waiting = prepared("Regular", "Anime version")
    expect([ editions(lettered), editions(waiting) ]).to eq([ %w[A B], [ "Regular", nil ] ])
    expect([ due(lettered), due(waiting) ]).to eq([ nil, nil ])

    add("Anime", "Realistic")
    expect([ due(lettered), due(waiting) ]).to eq(%w[variant_values variant_values])
    expect { again(lettered) and again(waiting) }.not_to change { questions }

    expect([ editions(lettered), editions(waiting) ]).to eq([ %w[Anime Realistic], %w[Regular Anime] ])
    expect(lettered.variants.map { |variant| variant.origin_of("edition") }).to eq(%w[supplier supplier])
    expect(lettered.variants.map(&:sku)).to eq(%w[some-studio-messmer-anime some-studio-messmer-realistic])
  end

  it "takes the place of an edition a model gave" do
    held = prepared("Anime ver.", "Realistic ver.")
    held.variants.zip(%w[Regular Deluxe]).each { |variant, edition| variant.prepare("model", edition: edition) && variant.save! }
    add("Anime", "Realistic")
    again(held)

    expect(editions(held)).to eq(%w[Anime Realistic])
  end

  # The page says so: add all words of a listing. Here the model names no edition for the other word.
  it "leaves a lettered listing to a person where only one of its two words was added" do
    lettered = prepared("Anime ver.", "Bareleg")
    add("Anime")
    again(lettered)

    expect(editions(lettered)).to eq([ "Anime", nil ])
    expect(lettered.reload.review_reasons.map { |entry| entry["code"] }).to include("variant_values_missing")
  end

  it "leaves the other word to the model where only one was added: with an edition from it the listing does not wait" do
    store_shop_values(editions: %w[Naughty])
    lettered = prepared("Anime ver.", "Bareleg")
    add("Anime")
    stub_openai_pipeline("variant_options" => ->(body) { openai_variant_options(body, { "Bareleg" => { "edition" => "Naughty" } }, {}) })
    again(lettered)

    expect(editions(lettered)).to eq(%w[Anime Naughty])
    expect(lettered.reload.state).to eq("ready")
  end

  it "moves no letter of values the supplier lettered, and is read in a listing that holds nothing yet" do
    lettered = prepared("A: Anime", "B: Realistic")
    add("Anime", "Realistic")
    again(lettered)

    expect(editions(lettered)).to eq(%w[A B])
    expect(editions(prepared("A: Anime", "B: Realistic"))).to eq(%w[Anime Realistic])
  end

  it "changes no edition a person set and no variant the shop has" do
    set, sold = prepared("Anime ver.", "Realistic ver."), prepared("Anime ver.", "Realistic ver.")
    set.variants.first.tap { |variant| variant.correct(edition: "Deluxe") }.save!
    link = sold.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com")
    sold.variants.each_with_index do |variant, index|
      link.shop_variants.create!(prepared_variant: variant, basis: "created", shopify_variant_id: "gid://shopify/ProductVariant/#{index}", inventory_item_id: "gid://shopify/InventoryItem/#{index}")
    end
    add("Anime", "Realistic")
    [ set, sold ].each { |prepared| again(prepared) }

    expect([ editions(set), editions(sold) ]).to eq([ %w[Deluxe Realistic], %w[A B] ])
  end
end
