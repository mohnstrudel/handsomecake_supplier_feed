require "rails_helper"

# Acceptance test for the real page
# https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/
#
# The fixture is the page as served to the application on 2026-12-03 (session
# tokens redacted), together with the storefront price lookups and image checks
# recorded during that fetch.
RSpec.describe "FNC regression: Singularity Studio Messmer with LED" do
  let(:data) { parse_fnc_product("messmer") }
  let(:variant) { data.variants.sole }

  describe "identity" do
    it "extracts the supplier product ID and canonical URL" do
      expect(data.external_id).to eq("21577")
      expect(data.canonical_url).to eq("https://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/")
      expect(data.title).to eq("【PRE-ORDER】Singularity Studio Messmer with LED")
    end
  end

  describe "prices" do
    it "reports the actual full purchase price, not the deposit the storefront displays" do
      expect(fnc_page("messmer").listed_price.amount).to eq(BigDecimal("209"))

      expect(variant.full_price).to eq(BigDecimal("609.00"))
      expect(variant.full_price).not_to eq(fnc_page("messmer").listed_price.amount)
    end

    it "separates deposit, remaining balance and instalments from the full price" do
      expect(variant.deposit_price).to eq(BigDecimal("209.00"))
      expect(variant.remaining_balance).to eq(BigDecimal("400.00"))
      expect(variant.installment_plan).to eq(
        [ { "label" => "First month", "amount" => "200.00" }, { "label" => "Second month", "amount" => "200.00" } ]
      )
      expect(variant.currency).to eq("USD")
      expect(data.currency).to eq("USD")
    end

    it "uses exact decimals, never floats" do
      expect([ variant.full_price, variant.deposit_price, variant.remaining_balance ]).to all(be_a(BigDecimal))
    end

    it "takes the full price from the storefront's own 'Full payment' price and finds every source in agreement" do
      expect(variant.price_source).to eq("storefront_option_price")
      expect(variant.raw["price_candidates"]["full"]).to eq(
        "storefront_option_price" => "609.00 USD", "specification_field" => "609.00 USD", "description_payment_plan" => "609.00 USD"
      )
      expect(variant.raw["price_candidates"]["deposit"].values.uniq).to eq([ "209.00 USD" ])
    end

    it "treats 'Payment Choice' as a payment option, not as product variants" do
      expect(data.variants.size).to eq(1)
      expect(variant.name).to eq("Default")
      expect(variant.options).to eq({})
    end

    it "still finds 609.00 from the specification field when the storefront lookup is unavailable" do
      offline = parse_fnc_product("messmer", auxiliary: {}).variants.sole

      expect(offline.full_price).to eq(BigDecimal("609.00"))
      expect(offline.deposit_price).to eq(BigDecimal("209.00"))
      expect(offline.price_source).to eq("specification_field")
    end
  end

  describe "specifications" do
    it "extracts and normalises the product attributes" do
      expect(data).to have_attributes(
        studio: "Singularity Studio",
        character: "Messmer",
        franchise: "Elden Ring",
        scale: "1:6",
        material: "PU+Resin",
        edition_size: 30,
        availability: "preorder",
        release_date_raw: "Q3 2027",
        release_date: Date.new(2027, 9, 30),
        release_date_precision: "quarter"
      )
      expect(data.dimensions).to eq("height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "raw" => "H68 W59 D42CM")
      expect(data.features).to include("LED")
    end

    it "leaves attributes the page does not state as nil instead of inventing them" do
      expect(data.product_type).to be_nil
      expect(data.packaging_dimensions).to be_nil
    end

    it "keeps the original source values next to the normalised ones" do
      expect(data.source_values).to be_a(Hash).and be_present
      expect(data.source_values.to_json).to include("H68 W59 D42CM", "Q3 2027", "609USD", "209USD")
    end

    it "produces no extraction warnings" do
      expect(data.warnings).to be_empty
    end
  end

  describe "gallery" do
    let(:expected_originals) do
      %w[
        455643/_2026-11-30_215318_647__64857.1796046991.jpg
        455644/_2026-11-30_215321_644__95442.1796046994.jpg
        455645/_2026-11-30_215320_108__36551.1796046995.jpg
        455641/_2026-11-30_215324_998__42189.1796046974.jpg
        455642/_2026-11-30_215323_310__52392.1796046974.jpg
      ].map { |path| "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/21577/#{path}?c=2" }
    end

    it "returns the original-resolution URL of every gallery image in gallery order" do
      expect(data.images.map(&:original_url)).to eq(expected_originals)
      expect(data.images.map(&:position)).to eq([ 0, 1, 2, 3, 4 ])
    end

    it "marks exactly the first gallery image as primary" do
      expect(data.images.map(&:primary)).to eq([ true, false, false, false, false ])
    end

    it "only exposes original URLs that were verified against the CDN" do
      expect(data.images.map(&:url_origin).uniq).to eq([ "derived_verified" ])
      expect(data.images.map(&:verification_status).uniq).to eq([ "verified" ])
      expect(data.images.map(&:content_type).uniq).to eq([ "image/jpeg" ])
    end

    it "keeps the largest in-page rendition for reference and never returns the downscaled zoom image" do
      data.images.each do |image|
        expect(image.source_url).to include("/images/stencil/2560w/products/21577/")
        expect(image.zoom_url).to include("/images/stencil/1280x1280/")
        expect(image.original_url).not_to eq(image.zoom_url)
      end
    end

    it "contains no logo, payment icon or image of another product" do
      urls = data.images.map(&:original_url)

      expect(urls).to all(include("/products/21577/"))
      expect(urls.join).not_to include("fnc_logo")
      expect(urls.uniq.size).to eq(5)
    end

    it "falls back to the largest URL printed in the page when the original could not be verified" do
      offline = parse_fnc_product("messmer", auxiliary: {})

      expect(offline.images.size).to eq(5)
      expect(offline.images.map(&:original_url)).to all(include("/images/stencil/2560w/products/21577/"))
      expect(offline.images.map(&:url_origin).uniq).to eq([ "page" ])
      expect(fnc_fixture("messmer.html")).to include(offline.images.first.original_url)
      expect(offline.warnings.map(&:code)).to eq([ "original_image_unverified" ])
    end
  end

  describe "through the whole pipeline" do
    let!(:supplier) { create(:fnc_supplier) }

    before do
      stub_fnc_robots
      stub_fnc_product("messmer")
    end

    it "imports the product by URL and serves the full price through the API serializer" do
      product = Synchronization::ManualImport.new(fnc_url("messmer")).call.product
      result = Synchronization::ProductSync.new(supplier: supplier).call(product)

      expect(result.outcome).to eq(:created)
      product = Product.find_by!(supplier: supplier, external_id: "21577")
      expect(product).to have_attributes(extraction_status: "complete", min_full_price: BigDecimal("609.00"), max_full_price: BigDecimal("609.00"))
      expect(product.images.count).to eq(5)

      json = Api::V1::ProductSerializer.new(product, view: "compact").as_json.as_json
      expect(json["variants"]).to eq([ { "name" => "Default", "full_price" => "609.00", "deposit_price" => "209.00", "currency" => "USD" } ])
      expect(json["images"].size).to eq(5)
      expect(json["images"]).to all(include("/images/stencil/original/products/21577/"))
      expect(json["extraction_warnings"]).to eq([])
    end
  end
end
