require "rails_helper"
require "rake"

# The read-only report of products the shop may have twice (#104).
RSpec.describe "rake shopify:duplicates" do
  include ShopifyHelpers

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:yor) { catalogue_product(7, "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio") }

  def invoke(env = {})
    Rake::Task["shopify:duplicates"].reenable
    output = StringIO.new
    original_stdout = $stdout
    $stdout = output
    with_env(env) { Rake::Task["shopify:duplicates"].invoke }
    output.string
  ensure
    $stdout = original_stdout
  end

  def prepared(character, state: "ready")
    create(:prepared_product, state: state, studio: "AstralSpirit Studio", character: character, title: "Spy x Family - #{character} | by AstralSpirit Studio",
                              supplier_product: create(:product, studio: "AstralSpirit Studio", character: character))
  end

  it "sends nothing when the shop is not configured, or no product is linked or ready" do
    prepared("Yor Forger", state: "review")

    expect { invoke }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was sent\./).to_stderr
    expect { invoke(configured) }.to raise_error(SystemExit).and output(/No prepared product is linked or ready\. Nothing was sent\./).to_stderr
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "prints the report, by queries, and no credential" do
    found = prepared("Yor Forger")
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue([ yor ])))

    output = invoke(configured)

    expect(output).to include("Prepared product #{found.id} ", "in the shop:  gid://shopify/Product/7 (active)", "new: Agreed: ", "1 unlinked", "Nothing was written.")
    expect(output).not_to include(ShopifyHelpers::TOKEN)
    expect(shopify_operations).to eq(%w[ShopCatalogue])
  end

  it "looks at the products it is told, whatever their state" do
    prepared("Yor Forger")
    named = prepared("Yor Briar", state: "review")
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue([ yor ])))

    output = invoke(configured.merge("PRODUCTS" => named.supplier_product.id.to_s))

    expect(output).to include("Prepared product #{named.id} (supplier product #{named.supplier_product.id}), review: ", "1 prepared product looked at.")
  end

  it "says so where the shop was not read completely" do
    prepared("Yor Forger")
    stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue([ yor ], count: 9)))

    expect { invoke(configured) }.to raise_error(SystemExit).and output(/The shop could not be asked: The shop's products were not read completely/).to_stderr
  end
end
