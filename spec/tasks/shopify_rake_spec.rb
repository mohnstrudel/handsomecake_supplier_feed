require "rails_helper"
require "rake"

RSpec.describe "rake shopify" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before { Rake::Task["shopify:inspect"].reenable }

  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

  def invoke(env = {})
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task["shopify:inspect"].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  it "sends nothing and says what is missing when the shop is not configured" do
    expect { invoke }.to raise_error(SystemExit).and output(
      /Shopify is not configured\. Nothing was sent\. Missing: SHOPIFY_SHOP_DOMAIN .*; SHOPIFY_CLIENT_ID and SHOPIFY_CLIENT_SECRET .*docs\/SHOPIFY\.md/
    ).to_stderr
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "names only the credentials when the domain is there" do
    expect { invoke("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP) }.to raise_error(SystemExit).and output(/Missing: SHOPIFY_CLIENT_ID and SHOPIFY_CLIENT_SECRET/).to_stderr
  end

  it "does not take another host for the shop" do
    expect { invoke(configured.merge("SHOPIFY_SHOP_DOMAIN" => "shop.example.com")) }.to raise_error(SystemExit).and output(/Missing: SHOPIFY_SHOP_DOMAIN/).to_stderr
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "reads the shop, prints the summary and writes the report" do
    stub_shop

    Dir.mktmpdir do |directory|
      stub_const("Shopify::InspectionReport::DIRECTORY", Pathname(directory))

      output = invoke(configured)

      expect(output).to include("Shopify inspection of test-shop.myshopify.com", "nothing was changed", "Product metafields (2):", "Full report: #{directory}/inspection-")
      expect(Dir.children(directory).sole).to match(/\Ainspection-\d{8}-\d{6}\.json\z/)
    end
    expect(shopify_tokens.uniq).to eq([ ShopifyHelpers::TOKEN ])
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq([ %w[query] ])
  end

  it "works with an app's client credentials" do
    stub_shop
    token_request = stub_shopify_token(shopify_token("issued-for-the-run"))

    Dir.mktmpdir do |directory|
      stub_const("Shopify::InspectionReport::DIRECTORY", Pathname(directory))
      invoke("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_CLIENT_ID" => ShopifyHelpers::CLIENT_ID, "SHOPIFY_CLIENT_SECRET" => ShopifyHelpers::CLIENT_SECRET)
    end

    expect(token_request).to have_been_made.once
    expect(shopify_tokens.uniq).to eq(%w[issued-for-the-run])
  end

  it "takes its options from the environment" do
    stub_shop

    Dir.mktmpdir do |directory|
      stub_const("Shopify::InspectionReport::DIRECTORY", Pathname(directory))

      output = invoke(configured.merge(
        "PRODUCTS" => "2", "SAMPLE_QUERY" => "vendor:Example", "SCAN" => "0",
        "SELLING_PLAN_GROUP" => "gid://shopify/SellingPlanGroup/77160218953", "FIND" => "76340855113, 5"
      ))

      expect(output).to include("Products: not scanned.", "asked for by ID:", "76340855113: gid://shopify/Location/76340855113  \"In Production\" (locations)", "5: not among what was read")
    end
    expect(shopify_requests.find { |body| body["query"].include?("InspectProductSample") }["variables"]).to eq("first" => 2, "query" => "vendor:Example")
    expect(shopify_operations).not_to include("InspectProductsOverview")
  end

  it "ends with Shopify's reason when the credentials are rejected, and writes no report" do
    stub_request(:post, shopify_url).to_return(status: 401, body: "")

    Dir.mktmpdir do |directory|
      stub_const("Shopify::InspectionReport::DIRECTORY", Pathname(directory))

      expect { invoke(configured) }.to raise_error(SystemExit).and output(/The inspection ended: Shopify rejected the access token \(HTTP 401\)\./).to_stderr
      expect(Dir.children(directory)).to be_empty
    end
  end
end
