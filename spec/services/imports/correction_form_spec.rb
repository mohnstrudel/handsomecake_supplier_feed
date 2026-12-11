require "rails_helper"

RSpec.describe Imports::CorrectionForm do
  let(:franchise) { create(:franchise, name: "Elden Ring") }
  let(:prepared) do
    create(
      :prepared_product, franchise: franchise, character: "Messmer", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio",
      release_date: Date.new(2027, 9, 30), release_date_basis: "supplier_date", edition_size: 288,
      dimensions: { "height" => 68, "width" => 59.5, "depth" => 42, "unit" => "cm", "raw" => "H68 W59.5 D42CM" },
      copy: { "heading" => "Messmer", "paragraph" => "A statue.", "features" => [ "LED flame" ] },
      translations: { "de" => { "heading" => "Messmer", "paragraph" => "Eine Statue.", "features" => [ "LED-Flamme" ] } }
    )
  end
  let(:variant) { create(:prepared_variant, prepared_product: prepared, name: "Regular", scale: "1:6", sku: "DRA-MESS-REG", price_eur: BigDecimal("549")) }

  def product_form(input) = described_class.for_product(prepared, input)
  def variant_form(input) = described_class.for_variant(variant, input)

  it "yields only what differs from the present values" do
    form = product_form(
      "title" => " #{prepared.title} ", "character" => "Messmer  the Impaler", "franchise_id" => franchise.id.to_s, "release_date" => "2027-09-30",
      "edition_size" => "288", "dimensions" => { "height" => "68", "width" => "59,5", "depth" => "42.0" },
      "copy" => { "heading" => "Messmer", "paragraph" => "A statue.", "features" => "LED flame\n" },
      "translations" => { "de" => { "heading" => "Messmer", "paragraph" => "Eine Statue.", "features" => "LED-Flamme" }, "fr" => { "heading" => "", "paragraph" => " ", "features" => "" } }
    )

    expect(form).to be_valid
    expect(form.attributes).to eq("character" => "Messmer the Impaler")
  end

  it "looks only at fields that were submitted" do
    expect(product_form({}).attributes).to eq({})
    expect(product_form("theme" => "").attributes).to eq({})
    expect(product_form("character" => "").attributes).to eq("character" => nil)
  end

  it "reads measurements in centimetres and drops the supplier's wording with them" do
    expect(product_form("dimensions" => { "height" => "70", "width" => "59.5", "depth" => "" }).attributes)
      .to eq("dimensions" => { "height" => 70, "width" => 59.5, "unit" => "cm" })
    expect(product_form("dimensions" => { "height" => "", "width" => "", "depth" => "" }).attributes).to eq("dimensions" => nil)
    expect(product_form("packed_size" => { "height" => "80", "width" => "70", "depth" => "50" }).attributes)
      .to eq("packed_size" => { "height" => 80, "width" => 70, "depth" => 50, "unit" => "cm" })
    expect(product_form("packed_size" => { "height" => "", "width" => "", "depth" => "" }).attributes).to eq({})
    expect(product_form("dimensions" => { "height" => "68cm" }).errors).to eq([ "Dimensions: centimetres as numbers, such as 42 or 42.5." ])
  end

  it "gives a date a person set its own basis" do
    expect(product_form("release_date" => "2028-01-31").attributes).to eq("release_date" => Date.new(2028, 1, 31), "release_date_basis" => "manual")
    expect(product_form("release_date" => "").attributes).to eq("release_date" => nil, "release_date_basis" => nil)
    expect(product_form("release_date" => "31.01.2028").errors).to eq([ "Release date: not a date (YYYY-MM-DD)." ])
  end

  it "keeps the translations of languages the form does not carry" do
    form = product_form("translations" => { "fr" => { "heading" => "Messmer", "paragraph" => "Une statue.", "features" => "Flamme LED" }, "xx" => { "heading" => "?" } })

    expect(form.attributes["translations"].keys).to eq(%w[de fr])
    expect(product_form("translations" => { "de" => { "heading" => "", "paragraph" => "", "features" => "" } }).attributes).to eq("translations" => nil)
  end

  it "takes a description apart: one paragraph, one feature per line" do
    form = product_form("copy" => { "heading" => " New ", "paragraph" => "One.\r\n\r\nTwo.", "features" => " A \r\n\r\nB" })

    expect(form.attributes).to eq("copy" => { "heading" => "New", "paragraph" => "One. Two.", "features" => %w[A B] })
    expect(product_form("copy" => { "heading" => "", "paragraph" => "", "features" => "" }).attributes).to eq("copy" => nil)
  end

  it "accepts only a franchise the directory has" do
    other = create(:franchise, name: "Bloodborne")

    expect(product_form("franchise_id" => other.id.to_s).attributes).to eq("franchise_id" => other.id)
    expect(product_form("franchise_id" => "").attributes).to eq("franchise_id" => nil)
    expect(product_form("franchise_id" => "1 OR 1=1").errors).to eq([ "Franchise: not one of the shop's franchises." ])
    expect(product_form("franchise_id" => "0").attributes).to eq({})
  end

  describe "a variant" do
    it "reads a price as an exact amount" do
      expect(variant_form("price_eur" => "559").attributes).to eq("price_eur" => BigDecimal("559"))
      expect(variant_form("price_eur" => "559,90").attributes["price_eur"]).to eq(BigDecimal("559.9")).and be_a(BigDecimal)
      expect(variant_form("price_eur" => "549.00").attributes).to eq({})
      expect(variant_form("price_eur" => "").attributes).to eq("price_eur" => nil)
      %w[-5 1e3 5.999 549€ 1.000,00].each { |text| expect(variant_form("price_eur" => text).errors).to eq([ "Price: an amount in EUR such as 549 or 549.00." ]), text }
    end

    it "reads a scale as 1:N, and an empty field as no scale" do
      expect(variant_form("scale" => "1/4").attributes).to eq("scale" => "1:4")
      expect(variant_form("scale" => "").attributes).to eq("scale" => nil)
      expect(variant_form("scale" => "1:6").attributes).to eq({})
      expect(variant_form("scale" => "quarter").errors).to eq([ "Scale: write it as 1:4." ])
    end

    it "takes name, edition, colour and SKU as text" do
      expect(variant_form("name" => "Regular", "edition" => " Deluxe ", "color" => "", "sku" => "DRA-MESS-DLX").attributes).to eq("edition" => "Deluxe", "sku" => "DRA-MESS-DLX")
    end

    it "reads a shipping cost as an exact amount, spelt as a price is" do
      %w[549 549.00 549,00].each do |text|
        expect(variant_form("manual_shipping_cost_eur" => text).attributes["manual_shipping_cost_eur"]).to eq(BigDecimal("549")).and be_a(BigDecimal)
      end
      expect(variant_form("manual_shipping_cost_eur" => "0").attributes).to eq("manual_shipping_cost_eur" => BigDecimal("0"))
      expect(variant_form("manual_shipping_cost_eur" => "250,5").attributes).to eq("manual_shipping_cost_eur" => BigDecimal("250.5"))
    end

    it "refuses a negative shipping cost or text, and changes nothing" do
      %w[-5 -0.01 abc 1e3 5.999 250€].each do |text|
        form = variant_form("manual_shipping_cost_eur" => text)
        expect(form.errors).to eq([ "Shipping cost: an amount in EUR, 0 or more, such as 250 or 250.00." ]), text
        expect(form.attributes).to eq({}), text
      end
    end

    it "does not make an empty shipping field a shipping of 0" do
      expect(variant_form("manual_shipping_cost_eur" => "").attributes).to eq({})
      expect(variant_form("manual_shipping_cost_eur" => "  ").attributes).to eq({})

      variant.correct(manual_shipping_cost_eur: BigDecimal("400"))
      expect(variant_form("manual_shipping_cost_eur" => "").attributes).to eq("manual_shipping_cost_eur" => nil)
      expect(variant_form("manual_shipping_cost_eur" => "400.00").attributes).to eq({})
    end

    it "names the shipping cost as a person reads it" do
      expect(described_class.name_of("manual_shipping_cost_eur")).to eq("shipping cost")
      expect(described_class.name_of("price_eur")).to eq("price eur")
    end
  end
end
