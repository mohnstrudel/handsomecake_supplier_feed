require "rails_helper"

# A person's word that the lines of the letters may be added to the
# description the shop has (owner, 2026-12-23, #117; docs/IMPORT.md,
# "Products the shop has"): what can be released, and how long it holds.
RSpec.describe Imports::VersionLineRelease do
  let(:by) { "anna@example.com" }
  let(:product) do
    supplier_listing(
      supplier: create(:fnc_supplier), original_title: "【PRE-ORDER】Some Studio 1:6 Pair", franchise: "Elden Ring", character: "Pair", studio: "Some Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2,
      variants: values.map { |value| { variant_key: value[0].downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
  end
  let(:values) { [ "A: Tokomaki", "B: Sufolaki" ] }
  let(:prepared) do
    prepare(product).prepared.reload.tap do |found|
      found.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "existing", title: found.title, linked_by: by)
      prepare(found.reload)
    end.reload
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B Regular Deluxe])
    stub_openai_pipeline
  end

  def fresh = PreparedProduct.find(prepared.id)
  def release = described_class.new(fresh)
  def decisions = Imports::Decisions.new(fresh, by: by)
  def release!(shown = release.digest) = decisions.release_version_lines(shown: shown)

  it "is of the text: who, when, the shop's product and the lines of every language" do
    expect(release).to have_attributes(released?: false, holds?: false, refusal: nil)
    expect(release!).to be(true)

    lines = [ %w[A Tokomaki], %w[B Sufolaki] ]
    expect(release).to have_attributes(holds?: true, by: by)
    expect(fresh.version_lines_release).to include("shop_product" => "gid://shopify/Product/7001", "lines" => { "en" => lines, "de" => lines, "fr" => lines })
    expect(prepared.decisions.sole).to have_attributes(action: "release_version_lines", decided_by: by)
    expect(release!).to be(false)
  end

  it "releases what the page showed, and nothing else" do
    shown = release.digest
    decisions.correct_version_lines("A" => "The elder")
    prepare(fresh)
    decisions.correct_version_lines({}, "de" => { "A" => "Die Ältere" }, "fr" => { "A" => "L'aînée" })
    prepare(fresh)

    expect { release!(shown) }.to raise_error(Imports::Error, /changed after the page was loaded/)
    expect(fresh.version_lines_release).to be_nil
  end

  it "holds no longer once a line, or a line in one language, is another" do
    release!
    decisions.correct_version_lines({}, "de" => { "A" => "Die Ältere" })
    prepare(fresh)

    expect(release).to have_attributes(released?: true, same?: false, holds?: false)
  end

  it "holds no longer once the product is linked to another one of the shop" do
    release!
    prepared.shop_product.update_columns(shopify_product_id: "gid://shopify/Product/7002")

    expect(release).not_to be_holds
  end

  it "does not hold, and nothing is released, while the product is on hold or not in the shop" do
    release!
    { "paused" => /on hold/, "stock_only" => /for its stock only/ }.each do |hold, why|
      fresh.update_columns(hold: hold)
      expect(release).not_to be_holds
      expect { release! }.to raise_error(Imports::Error, why)
    end
    fresh.update_columns(hold: nil)
    prepared.shop_product.destroy!
    expect(release.refusal).to include("does not have this product yet")
  end

  it "waits for a line in German and French where the English one is words: the app translates none for the shop" do
    decisions.correct_version_lines("A" => "with a lamp")
    prepare(fresh)
    expect(release.refusal).to eq("There is no German line for A and no French line for A yet. Write it first.")

    decisions.correct_version_lines({}, "de" => { "A" => "mit Lampe" }, "fr" => { "A" => "avec lampe" })
    prepare(fresh)
    expect(release.refusal).to be_nil
    expect(release.lines.transform_values(&:first)).to eq("en" => [ "A", "with a lamp" ], "de" => [ "A", "mit Lampe" ], "fr" => [ "A", "avec lampe" ])
  end

  it "waits for the step that writes the lines" do
    prepared.steps.find_by!(name: "version_lines").update!(input_fingerprint: nil)

    expect(release.refusal).to include("The lines have to be written first")
  end

  describe "a letter nothing explains" do
    let(:values) { [ "A: Tokomaki", "B" ] }

    it "keeps the others from being released" do
      expect(release.refusal).to eq("There is no line for B yet. Write it first.")
    end
  end

  it "is taken back, once" do
    release!

    expect(decisions.withdraw_version_lines).to be(true)
    expect(release).not_to be_released
    expect(decisions.withdraw_version_lines).to be(false)
  end
end
