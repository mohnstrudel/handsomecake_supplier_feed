require "rails_helper"
require "rake"

RSpec.describe "rake stock:*" do
  let!(:supplier) { create(:fnc_supplier) }

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before { Rake::Task.tasks.each(&:reenable) }

  def invoke(task, *arguments, env: {})
    output = StringIO.new
    original_stdout = $stdout
    original_env = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].reenable
    Rake::Task[task].invoke(*arguments)
    output.string
  ensure
    $stdout = original_stdout
    original_env&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  describe "stock:check_suppliers" do
    before do
      stub_fnc_robots
      stub_fnc_catalog_pages([ %w[messmer yagami] ])
      stub_fnc_product("messmer")
      stub_fnc_product("yagami")
      Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    end

    it "reads the prepared products' listings that are due, through the synchronisation" do
      Imports::Intake.call(supplier.products.find_by!(external_id: fnc_id("yagami")))
      supplier.products.update_all(last_scraped_at: 2.days.ago)

      output = invoke("stock:check_suppliers")

      expect(output).to match(/fnc\s+succeeded\s+read=1 updated=0 unchanged=1 failed=0/)
      expect(supplier.sync_runs.order(:id).last).to have_attributes(mode: "refresh", trigger: "cli")
    end

    it "says when nothing is due" do
      expect(invoke("stock:check_suppliers")).to eq("No listing is due.\n")
    end
  end

  describe "stock:purchases" do
    let!(:prepared) { stocked_product(skus: %w[messmer-regular], origin: "created", managed: true) }
    let(:file) { Rails.root.join("tmp", "purchases-#{SecureRandom.hex(4)}.csv") }

    before { File.write(file, "shopify_variant_id,amount,purchase_date,order_reference\n#{prepared.shop_variants.sole.number},3,#{Date.current.iso8601},SM-1\n") }
    after { FileUtils.rm_f(file) }

    it "is a dry run unless told to write" do
      output = invoke("stock:purchases", env: { "FILE" => file.to_s })

      expect(output).to include("line 2    new        messmer-regular", "1 rows: 1 new", "A dry run: nothing was recorded.")
      expect(Purchase.count).to eq(0)
    end

    it "records the new rows with the name of who said so" do
      output = invoke("stock:purchases", env: { "FILE" => file.to_s, "WRITE" => "yes", "BY" => "owner@example.com" })

      expect(output).to include("1 rows: 1 written")
      expect(Purchase.sole).to have_attributes(quantity: 3, source: "file", entered_by: "owner@example.com")
    end

    it "needs a name to write" do
      expect { invoke("stock:purchases", env: { "FILE" => file.to_s, "WRITE" => "yes", "BY" => "" }) }.to raise_error(SystemExit)
      expect(Purchase.count).to eq(0)
    end
  end

  describe "stock:status and stock:reconcile" do
    include ShopifyHelpers

    let!(:prepared) { stocked_product(skus: %w[messmer-regular], origin: "created", managed: true) }
    let(:variant) { prepared.shop_variants.sole }

    before { started_with(variant) }

    it "says from the database alone what a maintenance run would write" do
      shop_stated(variant, 0)

      output = invoke("stock:status")

      expect(output).to include(
        "#{prepared.shop_product.shopify_product_id} (prepared product #{prepared.id}, created):",
        "messmer-regular", "WRITE 0 -> 2 (refill)",
        "1 variants, 1 managed by the import: 1 not at the rule's number, 0 not read, 0 products with a closed or gone listing that are still on offer, 0 variants with more in the shop than the import last wrote, 0 variants not paired with their open listing any more, 0 variants whose last write got no answer yet.",
        "bin/rails shopify:push MAINTAIN=yes"
      )
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "reads the shop's stock with queries only, records it, and says what follows" do
      read_shop_references
      stub_shopify_with do |body|
        shopify_ok({ "nodes" => body.dig("variables", "ids").map { |item| { "id" => item, "inventoryLevel" => { "updatedAt" => Time.current.utc.iso8601, "quantities" => [ { "name" => "available", "quantity" => 1, "updatedAt" => Time.current.utc.iso8601 } ] } } } })
      end

      output = invoke("stock:reconcile", env: { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN })

      expect(output).to include("Read 1 variants of the shop and recorded 1 (a number older than the one known is not recorded).", "messmer-regular", "shop 1", "as the rule wants (on_offer)", "0 not at the rule's number")
      expect(variant.reload.shop_available).to eq(1)
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq([ "query" ])
    end

    it "reads nothing while the shop is not configured" do
      expect { invoke("stock:reconcile") }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was read\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end
  end
end
