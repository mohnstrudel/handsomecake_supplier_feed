require "rails_helper"

# Scale and measurements of a prepared variant (Imports::Steps::ReadVariants):
# what the supplier states, never worked out (owner, 2026-12-09). Edition and
# colour are the step variant_values' (variant_values_spec.rb).
RSpec.describe Imports::Steps::ReadVariants do
  let(:supplier) { create(:fnc_supplier) }

  before do
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def variants(scale: nil, dimensions: nil, variants: [ {} ])
    listing = supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio",
      scale: scale, dimensions: dimensions, variants: variants.map { |variant| { scale: nil, dimensions: nil }.merge(variant) }
    )
    prepare(listing, model: false).prepared.variants.reload
  end

  describe "the scale" do
    it "is the variant's own first" do
      expect(variants(scale: "1:6", variants: [ { scale: "1:4" } ]).map(&:scale)).to eq([ "1:4" ])
    end

    it "is read from an option that is nothing but a scale" do
      expect(variants(scale: "1:6/1:4", variants: [ { options: { "figure scale" => "1/6 Scale" } }, { variant_key: "large", options: { "figure scale" => "1:4" } } ]).map(&:scale))
        .to eq([ "1:6", "1:4" ])
    end

    it "is the listing's when the listing states exactly one" do
      expect(variants(scale: "1:6").map(&:scale)).to eq([ "1:6" ])
    end

    it "is none of the listing's when the listing states several" do
      expect(variants(scale: "1:6/1:4", dimensions: { "height" => 30, "unit" => "cm" }).map(&:scale)).to eq([ nil ])
    end

    # The owner, 2026-12-09: a scale nobody states is left out, not worked out.
    it "is not worked out from the height when nobody states one" do
      expect(variants(dimensions: { "height" => 24.2, "width" => 15.8, "unit" => "cm" }).map(&:scale)).to eq([ nil ])
      expect(variants(variants: [ { variant_key: "tall", dimensions: { "height" => 30, "unit" => "cm" } } ]).map(&:scale)).to eq([ nil ])
    end
  end

  it "takes the variant's measurements, else the listing's" do
    listed = variants(dimensions: { "height" => 60, "unit" => "cm" }, variants: [ {}, { variant_key: "small", dimensions: { "height" => 33, "unit" => "cm" } } ])

    expect(listed.map(&:dimensions)).to eq([ { "height" => 60, "unit" => "cm" }, { "height" => 33, "unit" => "cm" } ])
  end
end
