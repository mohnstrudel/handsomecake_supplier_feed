require "rails_helper"

# The option words the shop has no entry for, counted by code from the
# database alone (#99).
RSpec.describe Admin::OptionWords do
  let(:supplier) { create(:fnc_supplier) }

  before { store_shop_values(editions: %w[A B Combo Regular Deluxe Exclusive], colours: %w[Red], scales: [ "1:6", "1:4", "S plus" ]) }

  # A prepared product whose listing offers these values of one option, or
  # these variants ({ option => value }). editions: what its variants hold.
  def listing(*values, taken_in: Time.current, editions: [], title: "Made-up Studio Hero", **changes)
    options = values.map { |value| value.is_a?(Hash) ? value : { "Version" => value } }
    product = supplier_listing(supplier: supplier, original_title: title, images: 0,
                               variants: options.each_with_index.map { |row, index| { variant_key: "v#{index}", name: row.values.join(" | "), options: row } })
    PreparedProduct.create!({ import_key: SecureRandom.hex(4), created_at: taken_in }.merge(changes)).tap do |prepared|
      prepared.sources.create!(product: product, role: "primary", source_url: product.source_url)
      editions.each_with_index { |edition, index| prepared.variants.create!(variant_key: "v#{index}", name: "v#{index}", position: index, edition: edition) }
    end
  end

  def words = described_class.new.words
  def counts = words.to_h { |word| [ word.name, word.count ] }

  it "counts a word once per listing, whatever filler, letter, scale, case or order it is written with, the most used first" do
    listing("Anime ver.", "Realistic ver.")
    listing({ "Version" => "A: anime version", "Scale" => "1/6" }, { "Version" => "A: anime version", "Scale" => "1/4" })
    listing("1:4 Anime", "1:6 Anime")
    listing("REALISTIC", "Realistic edition")

    expect(words.map { |word| [ word.key, word.count ] }).to eq([ [ "anime", 3 ], [ "realistic", 2 ] ])
    expect(words.first).to have_attributes(name: "Anime", spellings: [ "A: anime version", "Anime", "Anime ver." ])
  end

  it "leaves out what the shop has as an edition, a colour or a scale, letters, numbers and sets" do
    listing("Regular ver.", "Standard", "B: Deluxe", "Red")
    listing("A", "Version B", "2")
    listing("S plus", "1:6", "Combo", "Maid + Swimsuit", "Full set", "Both")

    listing("A", "B", "A & B")
    listing("A", "B", "A/B ver.", "A-B")
    listing("Regular", "Deluxe", "Regular / Deluxe")
    expect(words).to be_empty

    listing("Anime", "Realistic", "Anime & Realistic", "Hat & Sword", "X-Mas ver.", "Mas")
    expect(counts.keys).to contain_exactly("Anime", "Realistic", "Hat & Sword", "X-Mas", "Mas")
  end

  # An entry "DX" would be given in place of "Deluxe".
  it "leaves out every short word the app knows for Regular, Deluxe and Exclusive, also where the shop lacks the edition" do
    listing(*Imports::VariantProposal::SCOPE_ABBREVIATIONS.keys.flat_map { |word| [ word.upcase, "#{word} ver." ] })
    listing("A: DX", "B: Reg.")
    expect(words).to be_empty

    ShopReference.where(name: "Exclusive").delete_all
    listing("EX")
    expect(words).to be_empty
  end

  it "leaves out two options code reads together as a tier and a figure (#116)" do
    listing(*[ "No DLC", "With DLC" ].product(%w[Hero Villain]).map { |dlc, figure| { "DLC" => dlc, "Figure" => figure } })
    expect(words).to be_empty

    listing({ "Pose" => "Standing", "Outfit" => "Maid" })
    expect(counts).to eq("Maid" => 1, "Standing" => 1)
  end

  # A name with a number is a figure's only where the title has it (Imports::VariantPair).
  it "reads two options with the title of each listing, also where two listings offer the same" do
    values = [ "No DLC", "With DLC" ].product([ "Unit 7", "Unit 8" ]).map { |dlc, figure| { "DLC" => dlc, "Figure" => figure } }
    listing(*values, title: "Made-up Studio Unit 7 & Unit 8")
    expect(words).to be_empty
    listing(*values, title: "Made-up Studio Hero")
    listing(*values, title: "Made-up Studio Unit 7 & Unit 8")

    expect(words.map(&:count).uniq).to eq([ 1 ])
  end

  it "reads the listing afresh, whatever its variants hold, and says which editions they have" do
    listing("A: Regular", "B: Anime", editions: %w[B A])
    listing("Anime", editions: [ "Deluxe" ])
    listing("Anime", "Maid", editions: [ "Deluxe", nil ])

    expect(counts).to eq("Anime" => 3, "Maid" => 1)
    expect(words.first.editions).to eq("Deluxe" => 2, "A" => 1)
    expect(words.last.editions).to eq({})
  end

  it "counts no excluded product, no listing that is not prepared and no former listing, and says how many the shop does not have" do
    listing("Anime")
    sold = listing("Anime")
    sold.create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com")
    former = listing("Anime", "Maid", state: "excluded").supplier_product
    sold.sources.create!(product: former, role: "alias", source_url: former.source_url)

    expect(words.sole).to have_attributes(count: 2, not_in_shop: 1)
  end

  it "counts no product taken in for its stock alone: no edition is ever given to it (#51)" do
    listing("Anime")
    listing("Anime", "Maid").update!(hold: "stock_only")

    expect(words.sole).to have_attributes(name: "Anime", count: 1)
  end

  it "names the newest listings as examples, by when the import took them in" do
    old, newest, middle, new = [ 9, 1, 5, 3 ].map { |days| listing("Anime", taken_in: days.days.ago) }

    expect(words.sole.examples.map(&:prepared_id)).to eq([ newest, new, middle ].map(&:id))
    expect(words.sole.listings.last.prepared_id).to eq(old.id)
  end

  it "keeps the words of one listing in a list of their own, whose number is what it lists, page by page" do
    2.times { listing("Anime") }
    listing(*Array.new(51) { |index| "Pose #{('a'..'zz').to_a[index + 26]}" })

    expect(described_class.new.counts).to eq("recurring" => 1, "once" => 51)
    expect(described_class.new.page(nil).map(&:name)).to eq([ "Anime" ])
    once = described_class.new({ "used" => "once" })
    expect([ once.page("1").size, once.page("2").size, once.page("99").size ]).to eq([ 50, 1, 1 ])
    expect(once.pagination).to include(page: 2, pages: 2, total: 51)
    expect(once.query).to eq("used" => "once")
    expect(described_class.new({ "used" => [ "once" ] }).query).to eq({})
  end

  it "says which words reached a number of listings in a period, each in one period only" do
    now = Time.current
    [ 5, 4, 3 ].each { |days| listing("Anime", taken_in: now - days.days) }
    2.times { listing("Maid", taken_in: now - 1.hour) }
    reached = ->(count, from, to) { described_class.new.reached(count, (now - from.days)...(now - to.days)).map(&:name) }

    expect(reached.call(3, 3.5, 2.5)).to eq([ "Anime" ])
    expect(reached.call(3, 2.5, 0)).to be_empty
    expect(reached.call(3, 4.5, 3.5)).to be_empty
    expect(reached.call(2, 2.5, 0)).to eq([ "Maid" ])
  end

  it "knows nothing without a reading of the shop's entries" do
    listing("Anime")
    ShopReference.delete_all

    expect(described_class.new).to have_attributes(read?: false, words: [], counts: { "recurring" => 0, "once" => 0 })
  end

  it "reads with a fixed number of statements" do
    listing("Anime", "Maid")
    # The shop's entries are loaded once and kept (Shopify::References.latest).
    words
    one = count_queries { words }
    3.times { listing("Anime", "Realistic") }
    expect(count_queries { words }).to eq(one)
  end
end
