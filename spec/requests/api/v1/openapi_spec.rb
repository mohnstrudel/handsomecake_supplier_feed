require "rails_helper"

RSpec.describe "API v1 OpenAPI document", type: :request do
  let(:t0) { Time.utc(2026, 11, 20, 12, 0, 0) }

  def document
    @document ||= begin
      get "/api/v1/openapi.json"
      expect(response).to have_http_status(:ok)
      JSON.parse(response.body)
    end
  end

  def schema_properties(name) = document.dig("components", "schemas", name, "properties").keys

  def recognize(path, verb)
    Rails.application.routes.recognize_path(path.gsub(/\{[^}]+\}/, "123"), method: verb)
  end

  # A published product with a variant, an image, a change and a sync run, so that every serializer is exercised.
  def create_catalog
    supplier = create(:fnc_supplier, last_successful_sync_at: t0,
                                     last_sync_checkpoint: { "version" => 1, "completed_at" => "2026-11-20T12:00:00.000000Z", "newest_identity" => "21577" })
    product = create(:product, :published, supplier: supplier, external_id: "21577", published_at: t0, content_changed_at: t0)
    variant = create(:product_variant, product: product, full_price: BigDecimal("609"))
    image = create(:product_image, product: product, primary: true)
    ProductVariantImage.create!(product_variant: variant, product_image: image)
    run = create(:sync_run, supplier: supplier, started_at: t0, finished_at: t0 + 1.minute)
    create(:product_change, product: product, sync_run: run, detected_at: t0)
    product
  end

  describe "GET /api/v1/openapi.json" do
    it "is served without authentication" do
      get "/api/v1/openapi.json"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
      expect(document["openapi"]).to eq("3.1.0")
      expect(document.dig("info", "title")).to eq("HandsomeCake Supplier Feed API")
      expect(document["paths"]).to be_a(Hash).and be_present
    end

    it "is also served to an authenticated client and as the default format" do
      get "/api/v1/openapi.json", headers: api_headers
      with_token = JSON.parse(response.body)

      get "/api/v1/openapi"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
      expect(JSON.parse(response.body)).to eq(with_token)
    end

    it "names this deployment as the server" do
      expect(document["servers"]).to eq([ { "url" => "http://www.example.com", "description" => "This deployment" } ])

      host! "feed.example.org"
      https!
      get "/api/v1/openapi.json"

      expect(JSON.parse(response.body)["servers"]).to eq([ { "url" => "https://feed.example.org", "description" => "This deployment" } ])
    end

    it "contains no data and no secret" do
      product = create_catalog

      get "/api/v1/openapi.json"

      expect(response.body).not_to include(api_token)
      expect(response.body).not_to include(product.original_title)
      expect(response.body).not_to include(product.source_url)
    end

    it "declares Bearer authentication for the whole API" do
      expect(document.dig("components", "securitySchemes", "bearerAuth")).to include("type" => "http", "scheme" => "bearer")
      expect(document["security"]).to eq([ { "bearerAuth" => [] } ])
    end

    it "documents a 401 response for every protected operation and marks only the health check as public" do
      document["paths"].each do |path, operations|
        operations.each do |verb, operation|
          if path == "/up"
            expect(operation["security"]).to eq([])
          else
            expect(operation).not_to have_key("security"), "#{verb.upcase} #{path} overrides the global security requirement"
            expect(operation["responses"]).to have_key("401"), "#{verb.upcase} #{path} does not document 401"
          end
        end
      end
    end
  end

  describe "GET /api/v1/openapi.yaml" do
    it "serves the same document as YAML without authentication" do
      get "/api/v1/openapi.yaml"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/yaml")
      expect(YAML.safe_load(response.body)).to eq(document)
    end

    it "is the committed docs/openapi.yaml with the server filled in" do
      committed = YAML.safe_load_file(Rails.root.join("docs/openapi.yaml"))

      expect(document.except("servers")).to eq(committed.except("servers"))
    end
  end

  describe "the documented paths" do
    it "all exist in the application routes" do
      expect(document["paths"].keys).to include("/api/v1/products", "/api/v1/products/{id}", "/feed.xml", "/feed.json", "/up")

      document["paths"].each do |path, operations|
        operations.each_key do |verb|
          recognized = recognize(path, verb.to_sym)

          expect(recognized[:controller]).not_to eq("api/v1/errors"), "#{verb.upcase} #{path} is documented but not routed"
        end
      end
    end

    it "under /api/v1 map to the API controllers" do
      api_paths = document["paths"].select { |path, _| path.start_with?("/api/v1") }
      controllers = api_paths.flat_map { |path, operations| operations.keys.map { |verb| recognize(path, verb.to_sym)[:controller] } }

      expect(api_paths.size).to eq(8)
      expect(controllers.uniq).to match_array(%w[api/v1/suppliers api/v1/products api/v1/sync_runs])
    end

    it "cover every data route of the API" do
      routed = Rails.application.routes.routes.filter_map do |route|
        controller = route.defaults[:controller].to_s
        next unless controller.start_with?("api/") && !%w[api/v1/openapi api/v1/errors].include?(controller)

        [ route.verb.downcase, route.path.spec.to_s.delete_suffix("(.:format)").gsub(/:(\w+)/, '{\1}') ]
      end
      documented = document["paths"].select { |path, _| path.start_with?("/api/") }.flat_map { |path, operations| operations.keys.map { |verb| [ verb, path ] } }

      expect(documented).to match_array(routed)
    end

    it "answer 200 to an authenticated request" do
      product = create_catalog

      document["paths"].each_key do |path|
        get path.sub("{id}", product.id.to_s), headers: api_headers

        expect(response).to have_http_status(:ok), "GET #{path} answered #{response.status}"
      end
    end

    it "refuse an unauthenticated request, except the health check" do
      product = create_catalog

      document["paths"].each_key do |path|
        get path.sub("{id}", product.id.to_s)

        expect(response).to have_http_status(path == "/up" ? :ok : :unauthorized), "GET #{path} answered #{response.status}"
      end
    end
  end

  describe "the documented schemas" do
    let!(:product) { create_catalog }

    it "list exactly the fields of a product in the full view" do
      api_get "/api/v1/products/#{product.id}", params: { view: "full" }
      data = json["data"]

      expect(data.keys + [ "changes_since" ]).to match_array(schema_properties("Product"))
      expect(data["variants"].first.keys).to match_array(schema_properties("Variant"))
      expect(data["images"].first.keys).to match_array(schema_properties("Image"))
    end

    it "list exactly the fields of a product in the compact view" do
      api_get "/api/v1/products/#{product.id}", params: { view: "compact" }
      data = json["data"]

      expect(data.keys + [ "changes_since" ]).to match_array(schema_properties("CompactProduct"))
      expect(data["variants"].first.keys).to match_array(document.dig("components", "schemas", "CompactProduct", "properties", "variants", "items", "properties").keys)
    end

    it "list exactly the fields of a change, a sync run and a supplier" do
      api_get "/api/v1/products/#{product.id}/changes"
      expect(json["data"].first.keys).to match_array(schema_properties("ProductChange"))

      api_get "/api/v1/sync_runs"
      expect(json["data"].first.keys).to match_array(schema_properties("SyncRun"))

      api_get "/api/v1/suppliers"
      expect(json["data"].first.keys).to match_array(schema_properties("Supplier"))
      expect(json["data"].first["checkpoint"].keys).to match_array(document.dig("components", "schemas", "Supplier", "properties", "checkpoint", "properties").keys)
    end

    it "list the pagination metadata" do
      api_get "/api/v1/products"

      expect(json["meta"].keys).to match_array(schema_properties("PageMeta"))
    end

    it "describe the error envelope and every error code the API answers with" do
      codes = document.dig("components", "schemas", "Error", "properties", "error", "properties", "code", "enum")

      get "/api/v1/products"
      expect(json.keys).to eq(document.dig("components", "schemas", "Error", "required"))
      emitted = [ json["error"]["code"] ]

      get "/api/v1/products", params: { token: "x" }
      emitted << json["error"]["code"]
      api_get "/api/v1/products", params: { limit: 0 }
      emitted << json["error"]["code"]
      expect(json["error"].keys).to match_array(document.dig("components", "schemas", "Error", "properties", "error", "properties").keys)
      api_get "/api/v1/products", params: { cursor: "garbage" }
      emitted << json["error"]["code"]
      api_get "/api/v1/products/0"
      emitted << json["error"]["code"]
      allow(FeedSettings).to receive(:api_tokens).and_return([])
      get "/api/v1/products"
      emitted << json["error"]["code"]

      expect(emitted).to eq(%w[unauthorized token_in_url invalid_parameter invalid_cursor not_found api_not_configured])
      expect(codes).to include(*emitted)
      expect(codes).to include("rate_limited")
    end

    it "document money as a string or null" do
      expect(document.dig("components", "schemas", "Money", "type")).to eq([ "string", "null" ])
      %w[full_price deposit_price remaining_balance].each do |field|
        expect(document.dig("components", "schemas", "Variant", "properties", field)).to eq("$ref" => "#/components/schemas/Money")
      end
    end

    it "use the same enumerations as the application" do
      schemas = document.dig("components", "schemas")
      parameters = document.dig("components", "parameters")

      expect(schemas.dig("Availability", "enum")).to match_array(Product::AVAILABILITIES)
      expect(schemas.dig("Product", "properties", "extraction_status", "enum")).to match_array(Product::EXTRACTION_STATUSES)
      expect(schemas.dig("ProductChange", "properties", "change_type", "enum")).to match_array(ProductChange::TYPES)
      expect(schemas.dig("SyncRun", "properties", "status", "enum")).to match_array(SyncRun::STATUSES)
      expect(schemas.dig("SyncRun", "properties", "mode", "enum")).to match_array(SyncRun::MODES)
      expect(schemas.dig("Image", "properties", "verification_status", "enum")).to match_array(ProductImage::VERIFICATION_STATUSES)
      expect(parameters.dig("view", "schema", "enum")).to match_array(Api::V1::BaseController::VIEWS)
      expect(parameters.dig("view", "schema", "default")).to eq("standard")
    end

    it "document the real page sizes" do
      limit = document.dig("components", "parameters", "limit", "schema")

      expect(limit).to include("minimum" => 1, "maximum" => FeedSettings.api_page_size_max, "default" => FeedSettings.api_page_size_default)

      %w[/feed.json /feed.xml].each do |path|
        feed_limit = document.dig("paths", path, "get", "parameters").find { |parameter| parameter["name"] == "limit" }["schema"]

        expect(feed_limit).to include("minimum" => 1, "maximum" => FeedsController::MAX_ITEMS, "default" => FeedsController::DEFAULT_ITEMS)
      end
    end

    it "resolve every $ref" do
      references = response_references(document)

      expect(references).not_to be_empty
      references.each do |reference|
        expect(reference).to start_with("#/")
        expect(document.dig(*reference.delete_prefix("#/").split("/"))).not_to be_nil, "#{reference} does not resolve"
      end
    end
  end

  def response_references(node)
    case node
    when Hash then node.flat_map { |key, value| key == "$ref" ? [ value ] : response_references(value) }
    when Array then node.flat_map { |value| response_references(value) }
    else []
    end
  end
end
