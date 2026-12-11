require "rails_helper"

# One product in full, for a client that creates or updates a shop product from it.
RSpec.describe "MCP tool get_product", type: :request do
  let(:token) { issue_access_token }
  let(:supplier) { create(:fnc_supplier) }
  let(:tool) { FeedMcp::Tools::GetProduct }

  before { https! }

  def product_data(id) = tool_data("get_product", { id: id }, token: token)

  def tool_error(arguments)
    result = call_tool("get_product", arguments, token: token)
    expect(result["isError"]).to be(true)
    expect(result).not_to have_key("structuredContent")
    result["content"].first["text"]
  end

  let(:product) do
    create(:product, :published, supplier: supplier, external_id: "21615", original_title: "Light Yagami", studio: "Example Studio",
                                 edition_size: 288, material: "Resin", description: "Polystone statue.", features: [ "LED base" ],
                                 release_date: Date.new(2027, 7, 1), release_date_raw: "Q3 2027", release_date_precision: "quarter",
                                 dimensions: { "height" => "45.0", "width" => "30.0" },
                                 min_full_price: BigDecimal("239"), max_full_price: BigDecimal("349"),
                                 raw_data: { "source_values" => { "specifications" => { "Scale" => "1/6 & 1/4" } } })
  end

  describe "a published product" do
    let!(:small) do
      create(:product_variant, product: product, variant_key: "scale-1-6", name: "1:6", scale: "1:6", position: 0, options: { "Scale" => "1/6" },
                               full_price: BigDecimal("239"), deposit_price: BigDecimal("79"), remaining_balance: BigDecimal("160"))
    end
    let!(:large) do
      create(:product_variant, product: product, variant_key: "scale-1-4", name: "1:4", scale: "1:4", position: 1,
                               full_price: BigDecimal("349"), deposit_price: BigDecimal("129"), remaining_balance: BigDecimal("220"))
    end
    let!(:cover) do
      create(:product_image, product: product, position: 0, primary: true, alt_text: "Front view", verification_status: "verified",
                             url_origin: "derived_verified", original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21615/1/front.jpg")
    end
    let!(:detail) { create(:product_image, product: product, position: 1, original_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/original/products/21615/2/back.jpg") }

    it "returns the attributes under the feed's field names" do
      data = product_data(product.id)["product"]

      expect(data).to include(
        "id" => product.id, "supplier" => "fnc", "external_id" => "21615", "title" => "Light Yagami", "studio" => "Example Studio",
        "scale" => "1:6", "material" => "Resin", "availability" => "preorder", "edition_size" => 288, "description" => "Polystone statue.",
        "features" => [ "LED base" ], "release_date" => "2027-07-01", "release_date_raw" => "Q3 2027", "release_date_precision" => "quarter",
        "dimensions_cm" => { "height" => "45.0", "width" => "30.0" }, "packaging_dimensions_cm" => nil,
        "source_url" => product.source_url, "extraction_status" => "complete", "needs_review" => false, "delisted_at" => nil
      )
      expect(data["source_values"]).to eq("specifications" => { "Scale" => "1/6 & 1/4" })
      expect(data["content_changed_at"]).to eq(product.content_changed_at.utc.iso8601)
    end

    it "returns every variant with full price, deposit and currency as decimal strings" do
      variants = product_data(product.id)["product"]["variants"]

      expect(variants.map { |variant| variant.slice("id", "key", "name", "scale", "full_price", "deposit_price", "remaining_balance", "currency") }).to eq([
        { "id" => small.id, "key" => "scale-1-6", "name" => "1:6", "scale" => "1:6", "full_price" => "239.00", "deposit_price" => "79.00", "remaining_balance" => "160.00", "currency" => "USD" },
        { "id" => large.id, "key" => "scale-1-4", "name" => "1:4", "scale" => "1:4", "full_price" => "349.00", "deposit_price" => "129.00", "remaining_balance" => "220.00", "currency" => "USD" }
      ])
      expect(variants.first).to include("options" => { "Scale" => "1/6" }, "price_source" => "storefront_option_price", "installment_plan" => [])
    end

    it "returns the gallery in order as original-resolution URLs on the supplier's CDN" do
      images = product_data(product.id)["product"]["images"]

      expect(images.map { |image| image["id"] }).to eq([ cover.id, detail.id ])
      expect(images.first).to include(
        "url" => cover.original_url, "position" => 0, "primary" => true, "alt" => "Front view", "verification_status" => "verified",
        "width" => nil, "height" => nil, "variant_ids" => []
      )
      expect(images.last).to include("primary" => false, "verification_status" => "unverified")
      expect(images.map { |image| URI.parse(image["url"]).host }.uniq).to eq([ "cdn11.bigcommerce.com" ])
    end

    it "links an image to the variants it belongs to" do
      ProductVariantImage.create!(product_variant: large, product_image: detail)

      data = product_data(product.id)["product"]

      expect(data["images"].last["variant_ids"]).to eq([ large.id ])
      expect(data["variants"].last["image_ids"]).to eq([ detail.id ])
      expect(data["variants"].first["image_ids"]).to eq([])
    end

    it "adds the latest recorded changes, newest first" do
      create(:product_change, product: product, change_type: "created", field_name: nil, previous_value: nil, new_value: { "variants" => 2 }, detected_at: 3.days.ago)
      create(:product_change, product: product, change_type: "price_change", detected_at: 1.hour.ago)

      changes = product_data(product.id)["recent_changes"]

      expect(changes.map { |change| change["change_type"] }).to eq(%w[price_change created])
      expect(changes.first).to include("field" => "variants.default.full_price", "previous_value" => { "value" => "300.00" }, "new_value" => { "value" => "320.00" })
    end

    it "returns at most ten changes" do
      create_list(:product_change, 12, product: product)

      expect(product_data(product.id)["recent_changes"].size).to eq(10)
    end

    it "is the product the admin shows under the same number" do
      sign_in_admin
      get admin_product_path(product)
      expect(response.body).to include("Light Yagami")

      expect(product_data(product.id)["product"]["title"]).to eq("Light Yagami")
    end

    it "matches the announced output schema" do
      create(:product_change, product: product)

      expect { tool.output_schema.validate_result(product_data(product.id)) }.not_to raise_error
    end

    it "returns what the REST API returns for the same product" do
      api_get "/api/v1/products/#{product.id}", params: { view: "full" }
      from_rest = json["data"]

      expect(product_data(product.id)["product"]).to eq(from_rest)
    end

    # They are for the person who prepares a product for the shop (#48).
    it "does not hand on the shipping costs a page states" do
      product.update!(raw_data: product.raw_data.deep_merge("source_values" => { "shipping_costs" => [ { "region" => "EU", "cost" => "$50/50-75USD" } ] }))

      data = product_data(product.id)["product"]

      expect(data["source_values"]).to eq("specifications" => { "Scale" => "1/6 & 1/4" })
      expect(data.to_json).not_to include("50-75USD")
    end
  end

  describe "values the supplier did not state" do
    it "stay null: an unknown full price is not replaced by the deposit, an unknown currency is not assumed" do
      create(:product_variant, product: product, full_price: nil, remaining_balance: nil, currency: nil, deposit_price: BigDecimal("99"), price_source: nil)
      product.update!(min_full_price: nil, max_full_price: nil, currency: nil, edition_size: nil, release_date: nil, release_date_raw: nil, dimensions: nil)

      data = product_data(product.id)["product"]

      expect(data["variants"].first).to include("full_price" => nil, "remaining_balance" => nil, "currency" => nil, "deposit_price" => "99.00")
      expect(data).to include("edition_size" => nil, "release_date" => nil, "release_date_raw" => nil, "dimensions_cm" => nil)
    end

    it "come with the extraction warnings that explain them" do
      product.update!(extraction_status: "partial", needs_review: true,
                      extraction_warnings: [ { "code" => "full_price_missing", "severity" => "error", "message" => "No full price found" } ])

      data = product_data(product.id)["product"]

      expect(data).to include("extraction_status" => "partial", "needs_review" => true)
      expect(data["extraction_warnings"]).to eq([ { "code" => "full_price_missing", "severity" => "error", "message" => "No full price found" } ])
    end
  end

  describe "products in other states" do
    it "returns a product whose details are still pending, without inventing any" do
      pending_product = create(:product, supplier: supplier, original_title: nil)

      data = product_data(pending_product.id)

      expect(data["product"]).to include("extraction_status" => "pending", "title" => nil, "variants" => [], "images" => [], "published_at" => nil)
      expect { tool.output_schema.validate_result(data) }.not_to raise_error
    end

    it "returns a delisted product with the time it disappeared" do
      product.update!(delisted_at: 1.day.ago, availability: "discontinued")

      expect(product_data(product.id)["product"]).to include("availability" => "discontinued", "delisted_at" => product.delisted_at.utc.iso8601)
    end
  end

  describe "the smoke test: product 3" do
    it "returns the product with feed id 3" do
      third = create(:product, :published, id: 3, supplier: supplier, original_title: "Third product")

      expect(product_data(3)["product"]).to include("id" => third.id, "title" => "Third product")
    end
  end

  describe "errors the model can act on" do
    it "reports an unknown id as a tool error" do
      message = tool_error(id: 987_654)

      expect(message).to eq("There is no product with id 987654. Use an id returned by list_product_changes.")
    end

    it "requires the id" do
      expect(tool_error({})).to include("id")
    end

    it "accepts only a positive whole number" do
      [ "3", 0, -1, 2.5, "fnc:21577", nil ].each do |id|
        expect(tool_error(id: id)).to be_present, "id #{id.inspect} was accepted"
      end
    end
  end
end
