require "rails_helper"
require "rake"

# The tasks that read the shop's references and print what a prepared
# product would be in the shop.
RSpec.describe "rake shopify:references and shopify:plan" do
  include ShopifyHelpers

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:supplier) { create(:fnc_supplier) }

  def invoke(task, env = {})
    Rake::Task[task].reenable
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  def ready_product
    seed_ai_prices
    store_rate
    stub_openai_pipeline
    listing = supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio", scale: "1:6")
    prepare(listing).prepared
  end

  def in_directory
    Dir.mktmpdir do |directory|
      stub_const("Shopify::PlanReport::DIRECTORY", Pathname(directory))
      yield directory
    end
  end

  describe "shopify:references" do
    it "sends nothing when the shop is not configured" do
      expect { invoke("shopify:references") }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "reads the shop, takes its franchises in and says what it found" do
      prepared = ready_product
      stub_shop_references

      output = invoke("shopify:references", configured)

      expect(output).to include("nothing was changed in the shop", "entry: vendor_manufacturer", "publication", "Franchises of the shop in the directory: 3 linked, of these 2 new.", "Prepared products looked at again: 1")
      expect(prepared.reload.state).to eq("ready")
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "leaves what was stored when the shop cannot be read" do
      stub_shop_references("ReferenceLocations" => shopify_denied("locations", "read_locations"))

      expect { invoke("shopify:references", configured) }.to raise_error(SystemExit).and output(/were not read, and what was stored is unchanged: Access denied/).to_stderr
      expect(ShopReference.count).to eq(0)
    end
  end

  describe "shopify:plan" do
    it "says so when no product is ready" do
      expect { invoke("shopify:plan") }.to raise_error(SystemExit).and output(/No prepared product was found that is ready/).to_stderr
    end

    it "prints the plan of every ready product, asks the shop for existing ones and writes the plans to a file" do
      prepared = ready_product
      read_shop_references
      shopify_requests.clear

      in_directory do |directory|
        output = invoke("shopify:plan", configured)

        expect(output).to include(
          "Prepared product #{prepared.id} (supplier product #{prepared.supplier_product.id}): ready for the shop as a draft",
          "Title:        Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio", "dragon-studio-messmer-regular-1-to-6", "stock 2 at Main Warehouse",
          "hsmc_meta.franchise            Elden Ring", "Translation de: Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio",
          "Sales channels (2): Online Store, Shop", "Selling plan: Partial Payments (of Seal Subscriptions, not assignable by this app)",
          "1 of 1 could be created as drafts. Nothing was written", "The shop was asked for existing SKUs and titles."
        )
        file = JSON.parse(File.read(File.join(directory, Dir.children(directory).sole)))
        expect(file).to include("read_only" => true)
        expect(file["plans"].sole).to include("prepared_id" => prepared.id, "stock_location" => { "id" => "gid://shopify/Location/11", "name" => "Main Warehouse" })
      end
      expect(shopify_operations.uniq).to eq(%w[ExistingVariants ExistingProducts])
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "says what stands in the way" do
      ready_product
      read_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => { "nodes" => [
        { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer-regular-1-to-6", "product" => { "id" => "gid://shopify/Product/7", "title" => "Old Messmer", "status" => "DRAFT" } }
      ] } }))

      in_directory do
        output = invoke("shopify:plan", configured)

        expect(output).to include("NOT ready for the shop", "Stands in the way:", "sku_in_shop: The shop already has the SKU dragon-studio-messmer-regular-1-to-6: \"Old Messmer\" (draft, gid://shopify/Product/7).", "0 of 1 could be created")
      end
    end

    it "does not ask the shop with CHECK=no, and not without credentials" do
      prepared = ready_product
      read_shop_references
      shopify_requests.clear

      in_directory do
        expect(invoke("shopify:plan", configured.merge("CHECK" => "no", "PRODUCTS" => prepared.supplier_product.id.to_s))).to include("The shop was not asked for existing SKUs and titles.")
        expect(invoke("shopify:plan")).to include("The shop was not asked")
      end
      expect(shopify_requests).to be_empty
    end
  end
end
