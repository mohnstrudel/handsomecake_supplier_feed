require "rails_helper"
require "rake"

# The free count of #96 (BG): how many listings that wait for a person
# because of their variants have lines in the description the variant
# question carries. It reads the database and nothing else.
RSpec.describe Imports::VariantEvidence do
  let(:supplier) { create(:fnc_supplier) }
  let(:missing) { { "code" => "variant_values_missing", "detail" => "Version: a person sets the editions.", "step" => "variant_values" } }

  def prepared(description:, reasons: [ missing ], values: %w[A B], external_id: SecureRandom.hex(4))
    product = supplier_listing(
      supplier: supplier, external_id: external_id, description: description,
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
    Imports::Intake.call(product).tap { |row| row.update_columns(review_reasons: reasons, state: reasons.any? ? "review" : "ready") }
  end

  let!(:named) { prepared(description: "FNC Select – Artistry in every detail.\nA: statue only\nB: with a backdrop\nPrice:239USD") }
  let!(:boilerplate) { prepared(description: parse_fnc_product("messmer").description) }
  let!(:unnamed) { prepared(description: "Weapon accessories\n- Rasengan x2 (LED illuminated)") }

  before do
    prepared(description: "A: statue only", reasons: [ missing.merge("code" => "variant_values_unconfirmed", "acknowledged" => { "by" => "owner@example.com" }) ])
    prepared(description: "A: statue only", reasons: [])
    prepared(description: "A: statue only", reasons: [ missing.merge("step" => "identity", "code" => "sku_incomplete") ])
    prepared(description: "A: statue only").create_shop_product!(shopify_product_id: "gid://shopify/Product/7101", origin: "created", linked_by: "owner@example.com")
  end

  it "counts the waiting listings not in the shop, those with a line after the cut, and those with a line that names a value" do
    expect(described_class.new.counts).to have_attributes(waiting: 3, with_lines: 2, naming: 1)
  end

  # #101: the same question the step puts to itself before it is asked again.
  it "counts the waiting listings with an option of versions that holds nothing: not a lettered one, not one of four values" do
    store_shop_values(editions: %w[A B Regular], colours: %w[Red], scales: %w[1:6])
    lettered = prepared(description: nil)
    %w[A B].each_with_index { |letter, index| lettered.variants.create!(variant_key: "v#{index}", position: index, name: letter, edition: letter, field_origins: { "edition" => "supplier" }) }
    prepared(description: nil, values: %w[A B C Tokomaki])

    expect(described_class.new.counts).to have_attributes(waiting: 5, pending: 3)
  end

  it "gives the lines the question would carry, without the payment plan or the supplier's standing line" do
    expect(described_class.lines(named.supplier_product)).to eq([ "A: statue only", "B: with a backdrop" ])
    expect(described_class.lines(boilerplate.supplier_product)).to eq([])
  end

  it "asks nobody and writes nothing" do
    stamps = -> { [ PreparedProduct.maximum(:updated_at), PreparedProduct.count, ImportStep.count, AiRequest.count, Product.maximum(:updated_at) ] }
    before = stamps.call
    described_class.new.counts

    expect(stamps.call).to eq(before)
    expect(a_request(:any, /.*/)).not_to have_been_made
  end

  describe "bin/rails imports:variant_evidence" do
    before(:all) do
      Rake.application = Rake::Application.new
      Rails.application.load_tasks
    end

    before { Rake::Task["imports:variant_evidence"].reenable }

    def invoke(env = {})
      output = StringIO.new
      original = $stdout
      env.each { |key, value| ENV[key] = value }
      $stdout = output
      Rake::Task["imports:variant_evidence"].invoke
      output.string
    ensure
      $stdout = original
      env.each_key { |key| ENV.delete(key) }
    end

    it "prints the counts" do
      store_shop_values(editions: %w[A B Regular], colours: %w[Red], scales: %w[1:6])

      expect(invoke).to eq(
        "Listings not in the shop that wait for a person because of their variants: 3.\n" \
        "  with a line of the description after the cut: 2\n  with a line that names one of their option values: 1\n" \
        "  with an option of two or three versions that holds nothing (asked again once by #101): 3\n"
      )
    end

    it "prints the numbered lines of one listing, or that none is left" do
      expect(invoke("PRODUCT" => named.supplier_product.id.to_s)).to eq("Line 1: A: statue only\nLine 2: B: with a backdrop\n")
      Rake::Task["imports:variant_evidence"].reenable
      expect(invoke("PRODUCT" => boilerplate.supplier_product.id.to_s)).to eq("The description leaves no line after the cut.\n")
      expect(a_request(:any, /.*/)).not_to have_been_made
    end
  end
end
