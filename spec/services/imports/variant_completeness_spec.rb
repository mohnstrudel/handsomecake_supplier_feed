require "rails_helper"

# Check 12 of the variants (docs/IMPORT.md, "Variants"): complete and
# distinct, as Imports::VariantProposal checks a proposal and Imports::State
# a person's values (#116).
RSpec.describe Imports::VariantCompleteness do
  def row(label, edition: nil, color: nil, scale: nil) = [ label, { "edition" => edition, "color" => color, "scale" => scale } ]

  describe ".gaps" do
    it "finds nothing where each field is there for all or for none, and no two are alike" do
      expect(described_class.gaps([ row("one", edition: "Regular", scale: "1:6"), row("two", edition: "Deluxe", scale: "1:6") ])).to eq([])
      expect(described_class.gaps([ row("one", scale: "1:6"), row("two", scale: "1:4") ])).to eq([])
    end

    it "names the variants that lack what others have, field by field, and takes an empty value for none" do
      rows = [ row("one", edition: "Regular", color: "Red", scale: "1:6"), row("two", edition: "", color: "Blue"), row("three", edition: "Deluxe", scale: "1:6") ]

      expect(described_class.gaps(rows)).to eq([
        "\"two\" has no edition, which other variants have.", "\"three\" has no colour, which other variants have.", "\"two\" has no scale, which other variants have."
      ])
    end

    it "names the variants that would be alike, with what they share" do
      expect(described_class.gaps([ row("one", edition: "Regular", scale: "1:6"), row("two", edition: "Regular", scale: "1:6"), row("three", edition: "Deluxe", scale: "1:6") ]))
        .to eq([ "\"one\" and \"two\" would be alike: Regular / 1:6." ])
      expect(described_class.gaps([ row("one"), row("two") ])).to eq([ "\"one\" and \"two\" would be alike: nothing tells them apart." ])
    end

    it "asks nothing of a single variant" do
      expect(described_class.gaps([ row("one") ])).to eq([])
      expect(described_class.gaps([])).to eq([])
    end
  end

  describe ".settled?" do
    let(:prepared) { create(:prepared_product) }

    def variant(key, edition, locked: true, status: "active", **values)
      create(:prepared_variant, prepared_product: prepared, variant_key: key, edition: edition, status: status, locked_fields: locked ? %w[edition] : [], **values)
    end

    def in_shop(variant)
      link = prepared.shop_product || prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "created", linked_by: "owner@example.com")
      link.shop_variants.create!(prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}", basis: "created", sku: "sku-#{variant.id}")
    end

    it "holds where every offered variant has its edition from a person and nothing is missing" do
      variant("one", "Limited")
      variant("two", "Naughty")

      expect(described_class.settled?(prepared.variants.reload)).to be(true)
    end

    it "does not hold while one edition is not a person's, one is missing, or two are alike" do
      variant("one", "Limited")
      other = variant("two", "Naughty", locked: false)
      expect(described_class.settled?(prepared.variants.reload)).to be(false)

      other.update!(locked_fields: %w[edition], edition: nil, field_origins: {})
      expect(described_class.settled?(prepared.variants.reload)).to be(false)

      other.update!(edition: "Limited")
      expect(described_class.settled?(prepared.variants.reload)).to be(false)
    end

    it "takes a variant of the shop as it is, and leaves out a withdrawn one and one left out for its price" do
      variant("one", "Limited")
      in_shop(variant("two", "Naughty", locked: false))
      variant("three", nil, locked: false, status: "excluded")
      variant("four", nil, locked: false, status: "withdrawn")

      expect(described_class.settled?(prepared.variants.reload)).to be(true)
    end

    it "does not hold for a colour or a scale only some of them have, nor without an offered variant" do
      expect(described_class.settled?(prepared.variants.reload)).to be(false)
      variant("one", "Limited", color: "Red")
      variant("two", "Naughty")

      expect(described_class.settled?(prepared.variants.reload)).to be(false)
    end
  end
end
