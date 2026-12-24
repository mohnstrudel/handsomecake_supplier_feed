require "rails_helper"

# What the lines in the other languages and the line of an "Exclusive"
# change for a product the shop has when they are deployed: nothing (#117,
# review of 2026-12-24). It gets none of them before the plan's part 4, so
# its state, what a push would do and its maintenance run are what they
# were, whether a model may be asked or not.
RSpec.describe "The deploy of the lines, for a product of the shop" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:no_seal) { Seal::Client.new(token: nil) }
  let(:editions) { [ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ] }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B Regular Exclusive] + editions)
    stub_openai_pipeline
  end

  def push(prepared, write: false, **options)
    Shopify::Push.new(by: by, client: shopify_client(allow_mutations: write), seal: no_seal, write: write, **options).call(prepared.reload)
  end

  # An extra and two figures: their lines are names, that of the "Exclusive" is words.
  def prepared_product
    prepare(supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Tokomaki & Sufolaki", franchise: "Elden Ring", character: "Tokomaki & Sufolaki", studio: "Some Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day",
      variants: [ "No", "Extra Tokomaki bust" ].product(%w[Tokomaki Sufolaki]).each_with_index.map do |(extra, figure), index|
        { variant_key: "v#{index}", name: "#{extra} | #{figure}", options: { "DLC" => extra, "Figure" => figure }, full_price: BigDecimal("300") }
      end
    )).prepared.reload
  end

  # As the code before left it: the letters' lines, no line of the
  # "Exclusive", the description translated without lines.
  def left_before(prepared)
    # A step of its own looks at a product anew once the shop has it.
    prepare(prepared.reload, force: %w[image_order])
    prepared.version_lines.where(label: "Exclusive").delete_all
    prepared.version_lines.each { |row| row.update!(translations: nil, field_origins: { "text" => "supplier" }) }
    prepared.steps.find_by!(name: "version_lines").update!(input_fingerprint: "c" * 64)
    prepared.steps.find_by!(name: "translation").update!(
      input_fingerprint: Imports::Fingerprint.digest({ "copy" => prepared.copy, "locked" => false }),
      result: { "details" => { "translated" => %w[de fr] }, "review" => [], "exclusion" => [], "notes" => [] }
    )
    AiResult.delete_all
    Imports::State.refresh!(prepared.reload)
    openai_requests.clear
  end

  def created
    prepared_product.tap do |prepared|
      @shop = WritableShop.new(self)
      [ "A", "B", *editions ].each_with_index { |name, index| shop.entries << { "id" => "gid://shopify/Metaobject/#{4900 + index}", "handle" => name.parameterize, "displayName" => name, "type" => "edition" } }
      Shopify::ReferenceSync.call(client: shopify_client)
      expect(push(prepared, write: true).problems.select { |problem| problem["blocks"] }).to be_empty
      left_before(prepared)
    end
  end

  # What a push, an activation and a maintenance run would do now, and the product's state.
  def standing(prepared)
    runs = [ {}, { activate: true }, { maintain: true, supplier_reader: ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) } } ].map do |options|
      push(prepared, **options).then { |found| [ found.action, found.status, found.steps.map { |step| step.slice("name", "status", "about") }, found.problems ] }
    end
    [ prepared.reload.state, prepared.review_reasons, prepared.eligibility, *runs ]
  end

  { "on" => true, "off" => false }.each do |word, model|
    it "changes neither its state nor its plan, its activation or its maintenance run, with model work #{word}, and asks nothing" do
      prepared = created
      # Both units are sold: the maintenance run has a refill to write.
      shop.product["variants"]["nodes"].each { |variant| shop.sell(variant["sku"], 2) }
      before = standing(prepared)
      expect(before.first).to eq("ready")
      expect(before.last[2]).to be_present

      expect(prepare(prepared.reload, model: model).ran).to eq(%w[version_lines])

      expect(standing(prepared)).to eq(before)
      expect(openai_requests).to be_empty
      expect(prepared.steps.find_by!(name: "translation")).to have_attributes(status: "succeeded")
      expect(prepared.version_lines.find_by(label: "Exclusive").text).to eq("Extra Tokomaki bust")
    end
  end

  it "holds back a new product alone, for the lines it is created with, while no model may be asked" do
    prepared = prepared_product
    left_before(prepared)
    prepare(prepared.reload, model: false)

    expect(prepared.reload.state).to eq("waiting")
    expect(prepared.steps.find_by!(name: "translation")).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")
    prepare(prepared)
    expect(prepared.reload.state).to eq("ready")
  end
end
