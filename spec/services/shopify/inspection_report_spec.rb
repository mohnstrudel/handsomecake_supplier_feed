require "rails_helper"

RSpec.describe Shopify::InspectionReport do
  def report(overrides = {}, **options)
    stub_shop(overrides)
    Shopify::Inspection.new(client: shopify_client, now: Time.utc(2026, 12, 7, 20, 30), selling_plan_group: "gid://shopify/SellingPlanGroup/77160218953", **options).call
  end

  it "writes everything that was read to a file named after the time of the inspection" do
    Dir.mktmpdir do |directory|
      path = described_class.write(report, directory: directory)

      expect(path.to_s).to eq(File.join(directory, "inspection-20261207-203000.json"))
      stored = JSON.parse(File.read(path))
      expect(stored.dig("sections", "shop", "data", "name")).to eq("HandsomeCake Test")
      expect(stored.dig("sections", "metaobjects", "franchise", "data", "items").size).to eq(2)
    end
  end

  it "contains no credential" do
    Dir.mktmpdir do |directory|
      text = File.read(described_class.write(report, directory: directory))

      expect(text).not_to include(ShopifyHelpers::TOKEN)
      expect(text).not_to match(/access_token|client_secret|X-Shopify/i)
    end
  end

  it "summarises what the import has to fit into" do
    summary = described_class.summary(report)

    expect(summary).to include(
      "Shopify inspection of test-shop.myshopify.com (API 2026-10,", "nothing was changed",
      "Shop: HandsomeCake Test (test-shop.myshopify.com), EUR, Europe/Berlin, plan Basic",
      "Missing for creating products: write_products, write_inventory, write_publications, write_translations, write_purchase_options",
      "Locations (2):", "In Production  gid://shopify/Location/76340855113",
      "Sales channels (2):", "Online Store  gid://shopify/Publication/1",
      "Languages (4):", "en English (primary)", "it Italian (not published)",
      "Product metafields (2):", "custom.franchise  metaobject_reference  \"Franchise\"  used 412x",
      "Variant metafields (1):", "custom.edition  single_line_text_field",
      "Metaobject types (2):", "franchise  \"Franchise\"  2 entries  fields: name:single_line_text_field, full_name:single_line_text_field", "Elden Ring, Re:Zero",
      "Selling plan groups:", "created by this app: none", "of all apps:", "Partial Payments (partial-payments)  gid://shopify/SellingPlanGroup/77160218953", "app seal-subscriptions, 310 products",
      "Products scanned: 3", "Product types: Collectibles > Comics > Figurines (2), (none) (1)", "Templates: free-shipping-product (2), (default) (1)",
      "Sample products (1, matching \"tag:SMM\"):", "ACTIVE, type \"Collectibles > Comics > Figurines\", template free-shipping-product, 1 variants, 8 media, 2 metafields",
      "selling plans: Partial Payments"
    )
    expect(summary).not_to include("Missing for this inspection")
  end

  it "says which part could not be read, and why" do
    summary = described_class.summary(report({
      "InspectLocations" => shopify_denied("locations", "read_locations"),
      "InspectSellingPlanGroups" => shopify_denied("sellingPlanGroups", "read_purchase_options"),
      "InspectSellingPlanGroup" => shopify_ok({ "sellingPlanGroup" => nil }),
      "InspectMetaobjects" => shopify_denied("metaobjects", "read_metaobjects"),
      "InspectScopes" => shopify_ok({ "currentAppInstallation" => { "accessScopes" => [ { "handle" => "read_products" } ] } })
    }))

    expect(summary).to include(
      "Locations: could not be read: AccessDeniedError: Access denied for locations field.",
      "Missing for this inspection: read_inventory, read_locations, read_publications",
      "created by this app: could not be read:", "asked for by ID: gid://shopify/SellingPlanGroup/77160218953 is not visible to this app",
      "entries could not be read: AccessDeniedError"
    )
  end

  describe "known references" do
    it "says what an ID the owner knows is in this shop" do
      summary = described_class.summary(report, references: [ "76340855113", " gid://shopify/SellingPlanGroup/77160218953 ", "999" ])

      expect(summary).to include(
        "Looked for:",
        "76340855113: gid://shopify/Location/76340855113  \"In Production\" (locations)",
        "  gid://shopify/SellingPlanGroup/77160218953  \"Partial Payments\" (selling_plan_groups)",
        "999: not among what was read"
      )
    end

    it "finds an ID that is only referred to, with the kind of object it is" do
      hits = described_class.find(report, [ "1" ])["1"]

      expect(hits.first["as"]).to eq("id")
      expect(hits).to include("id" => "gid://shopify/Publication/1", "label" => "Online Store", "section" => "publications", "as" => "id")
      expect(hits).to include("id" => "gid://shopify/Metaobject/1", "label" => "Elden Ring", "section" => "metaobjects", "as" => "id")
      expect(hits).to include("id" => "gid://shopify/Metaobject/1", "label" => nil, "section" => "product_sample", "as" => "value")
      expect(hits.map { |hit| hit["id"] }).not_to include("gid://shopify/Location/76340855113")
    end

    it "takes nothing but IDs" do
      expect(described_class.find(report, [ "In Production", "", "12 OR 1" ])).to eq({})
      expect(described_class.summary(report)).not_to include("Looked for:")
    end
  end

  it "says so when the products were not looked at" do
    summary = described_class.summary(report({}, sample: 0, scan_limit: 0))

    expect(summary).to include("Products: not scanned.", "Sample products (0, the newest):")
  end
end
