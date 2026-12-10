require "rails_helper"

RSpec.describe Shopify::Inspection do
  def inspect_shop(**options) = described_class.new(client: shopify_client, now: Time.utc(2026, 12, 7, 20, 30), **options).call
  def data(report, name) = report.dig("sections", name, "data")

  describe "a shop that lets the app read everything" do
    before { stub_shop }

    let(:report) { inspect_shop(selling_plan_group: "gid://shopify/SellingPlanGroup/77160218953") }

    it "reads every part" do
      expect(report).to include("generated_at" => "2026-12-07T20:30:00Z", "shop_domain" => ShopifyHelpers::SHOP, "api_version" => "2026-10", "read_only" => true)
      expect(report["sections"].keys).to eq(%w[
        shop access_scopes locations publications locales product_metafields variant_metafields metaobject_definitions metaobjects
        selling_plan_groups products_overview product_sample
      ])
      expect(report["sections"].except("metaobjects").values.map { |section| section["ok"] }).to all(be(true))
      expect(report["queries"]).to eq(shopify_requests.size)
    end

    it "sends nothing but queries" do
      report

      expect(shopify_requests).not_to be_empty
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq([ %w[query] ])
      expect(a_request(:post, shopify_url)).to have_been_made.times(shopify_requests.size)
      expect(a_request(:any, //)).to have_been_made.times(shopify_requests.size)
    end

    it "writes nothing into the database" do
      expect { report }.not_to(change { ActiveRecord::Base.connection.select_value("SELECT sum(n_tup_ins + n_tup_upd + n_tup_del) FROM pg_stat_xact_user_tables").to_i })
    end

    it "shows the shop, its locations, sales channels and languages" do
      expect(data(report, "shop")).to include("name" => "HandsomeCake Test", "currencyCode" => "EUR")
      expect(data(report, "locations").map { |location| location["name"] }).to eq([ "In Production", "Germany" ])
      expect(data(report, "publications").map { |publication| publication.dig("catalog", "title") }).to eq([ "Online Store", "Shop" ])
      expect(data(report, "locales").map { |locale| locale["locale"] }).to eq(%w[en de fr it])
    end

    it "compares the granted access scopes with what each kind of work needs" do
      expect(data(report, "access_scopes")).to include(
        "granted" => Shopify::Scopes::INSPECTION.sort, "missing_for_inspection" => [],
        "missing_for_import" => %w[write_products write_inventory write_publications write_translations write_purchase_options],
        "missing_optional" => %w[write_metaobjects], "missing_for_stock" => %w[write_inventory write_products]
      )
    end

    it "lists the metafield definitions of products and of variants" do
      expect(data(report, "product_metafields")["items"].map { |item| "#{item['namespace']}.#{item['key']}:#{item.dig('type', 'name')}" })
        .to eq(%w[custom.franchise:metaobject_reference custom.release_date:date])
      expect(data(report, "variant_metafields")["items"].sole).to include("key" => "edition", "validations" => [ include("name" => "choices") ])
      expect(shopify_requests.select { |body| body["query"].include?("InspectMetafieldDefinitions") }.map { |body| body.dig("variables", "ownerType") }).to eq(%w[PRODUCT PRODUCTVARIANT])
    end

    it "lists the metaobject types and the entries of each" do
      expect(data(report, "metaobject_definitions")["items"].map { |item| item["type"] }).to eq(%w[franchise studio])
      franchises = report.dig("sections", "metaobjects", "franchise", "data", "items")
      expect(franchises.map { |entry| entry["displayName"] }).to eq([ "Elden Ring", "Re:Zero" ])
      expect(franchises.last["fields"]).to eq("name" => "Re:Zero", "full_name" => "Re:Zero - Starting Life in Another World")
      expect(report.dig("sections", "metaobjects", "studio", "data")).to eq("items" => [], "truncated" => false)
    end

    it "shows which selling plan groups the app can see: its own, those of all apps, and the one asked for" do
      groups = data(report, "selling_plan_groups")

      expect(groups["own"]).to eq("ok" => true, "data" => [])
      expect(groups.dig("all_apps", "data").sole).to include("name" => "Partial Payments", "appId" => "seal-subscriptions")
      expect(groups.dig("requested", "data")).to include("id" => "gid://shopify/SellingPlanGroup/77160218953", "group" => include("name" => "Partial Payments"))
    end

    it "counts how the existing products are set up" do
      expect(data(report, "products_overview")).to eq(
        "scanned" => 3, "truncated" => false, "statuses" => { "ACTIVE" => 2, "DRAFT" => 1 },
        "product_types" => { "Collectibles > Comics > Figurines" => 2, "(none)" => 1 },
        "template_suffixes" => { "free-shipping-product" => 2, "(default)" => 1 },
        "vendors" => { "Example Studio" => 2, "Other Studio" => 1 }, "tags" => { "SMM" => 2, "Preorder" => 1 }
      )
    end

    it "looks closely at comparable products: those the earlier import tagged" do
      sample = data(report, "product_sample")
      product = sample["products"].sole

      expect(sample["query"]).to eq("tag:SMM")
      expect(product).to include("title" => "Elden Ring - Malenia | 1:4 Resin Statue | by Example Studio", "templateSuffix" => "free-shipping-product")
      expect(product.dig("variants", "nodes").sole).to include("sku" => "example-studio-malenia-regular-1-to-4", "inventoryItem" => include("unitCost" => { "amount" => "840.52", "currencyCode" => "EUR" }))
      expect(product["details"].keys).to eq(%w[category selling_plan_groups publications inventory translations])
      expect(product.dig("details", "category", "data", "fullName")).to end_with("Collectibles > Figurines")
      expect(product.dig("details", "inventory", "data").sole.dig("inventoryItem", "inventoryLevels", "nodes").sole.dig("location", "name")).to eq("In Production")
    end

    it "reads the translations in the published languages other than the shop's own" do
      expect(data(report, "product_sample")["products"].sole.dig("details", "translations").keys).to eq(%w[de fr])
    end
  end

  describe "a part the app may not read" do
    it "is reported with Shopify's reason and costs no other part" do
      stub_shop("InspectMetaobjectDefinitions" => shopify_denied("metaobjectDefinitions", "read_metaobject_definitions"))

      report = inspect_shop

      expect(report.dig("sections", "metaobject_definitions")).to eq(
        "ok" => false, "error" => "AccessDeniedError: Access denied for metaobjectDefinitions field. Required access: `read_metaobject_definitions` access scope."
      )
      expect(report.dig("sections", "metaobjects")).to eq({})
      expect(report["sections"].except("metaobject_definitions", "metaobjects").values.map { |section| section["ok"] }).to all(be(true))
    end

    it "is reported per metaobject type" do
      stub_shop("InspectMetaobjects" => ->(variables) { variables["type"] == "studio" ? shopify_denied("metaobjects", "read_metaobjects") : shopify_ok({ "metaobjects" => ShopifyHelpers.page(ShopifyHelpers::FRANCHISE_ENTRIES) }) })

      metaobjects = inspect_shop.dig("sections", "metaobjects")

      expect(metaobjects["franchise"]["ok"]).to be(true)
      expect(metaobjects["studio"]).to include("ok" => false, "error" => include("read_metaobjects"))
    end

    it "is reported per detail of a sample product" do
      stub_shop(
        "InspectProductSellingPlans" => shopify_denied("sellingPlanGroups", "read_purchase_options"),
        "InspectProductTranslations" => ->(variables) { variables["locale"] == "fr" ? shopify_denied("translations", "read_translations") : shopify_ok({ "product" => { "translations" => [] } }) }
      )

      details = data(inspect_shop, "product_sample")["products"].sole["details"]

      expect(details["selling_plan_groups"]).to include("ok" => false, "error" => include("read_purchase_options"))
      expect(details["category"]["ok"]).to be(true)
      expect(details["translations"].transform_values { |part| part["ok"] }).to eq("de" => true, "fr" => false)
    end

    it "shows a selling plan group the app cannot see as not visible, not as an error of the whole part" do
      stub_shop(
        "InspectSellingPlanGroups" => ->(variables) { variables["query"] ? shopify_denied("sellingPlanGroups", "read_purchase_options") : shopify_ok({ "sellingPlanGroups" => { "nodes" => [] } }) },
        "InspectSellingPlanGroup" => shopify_ok({ "sellingPlanGroup" => nil })
      )

      groups = data(inspect_shop(selling_plan_group: "gid://shopify/SellingPlanGroup/77160218953"), "selling_plan_groups")

      expect(groups["own"]).to eq("ok" => true, "data" => [])
      expect(groups["all_apps"]).to include("ok" => false)
      expect(groups["requested"]).to eq("ok" => true, "data" => { "id" => "gid://shopify/SellingPlanGroup/77160218953", "group" => nil })
    end

    it "is a field this API version does not know" do
      stub_shop("InspectPublications" => shopify_failure({ "message" => "Field 'catalog' doesn't exist on type 'Publication'", "extensions" => { "code" => "undefinedField" } }))

      report = inspect_shop

      expect(report.dig("sections", "publications")).to include("ok" => false, "error" => "GraphqlError: Field 'catalog' doesn't exist on type 'Publication'")
      expect(report.dig("sections", "locations", "ok")).to be(true)
    end
  end

  describe "rejected credentials" do
    it "end the inspection at once" do
      stub_request(:post, shopify_url).to_return(status: 401, body: "")

      expect { inspect_shop }.to raise_error(Shopify::AuthenticationError)
      expect(a_request(:post, shopify_url)).to have_been_made.once
    end
  end

  describe "long lists" do
    it "are read page by page" do
      pages = { nil => [ %w[a b], "cursor-1" ], "cursor-1" => [ %w[c], nil ] }
      stub_shop("InspectMetafieldDefinitions" => lambda { |variables|
        keys, cursor = pages.fetch(variables["after"])
        shopify_ok({ "metafieldDefinitions" => ShopifyHelpers.page(keys.map { |key| { "namespace" => "custom", "key" => key } }, more: !cursor.nil?, cursor: cursor) })
      })

      definitions = data(inspect_shop, "product_metafields")

      expect(definitions).to eq("items" => %w[a b c].map { |key| { "namespace" => "custom", "key" => key } }, "truncated" => false)
    end

    it "end at a limit, and say that there is more" do
      stub_const("#{described_class}::ENTRY_LIMIT", 3)
      requested = []
      stub_shop("InspectMetaobjects" => lambda { |variables|
        requested << variables["first"]
        entries = Array.new(variables["first"]) { |index| { "id" => "gid://shopify/Metaobject/#{requested.size}#{index}", "displayName" => "Entry", "fields" => [] } }
        shopify_ok({ "metaobjects" => ShopifyHelpers.page(entries, more: true, cursor: "next") })
      })

      entries = inspect_shop.dig("sections", "metaobjects", "franchise", "data")

      expect(entries["items"].size).to eq(3)
      expect(entries["truncated"]).to be(true)
      expect(requested.first).to eq(3)
    end

    it "limit the scan of products" do
      calls = 0
      stub_shop("InspectProductsOverview" => lambda { |variables|
        calls += 1
        products = Array.new(variables["first"]) { { "status" => "ACTIVE", "vendor" => "V", "productType" => "T", "templateSuffix" => nil, "tags" => [] } }
        shopify_ok({ "products" => ShopifyHelpers.page(products, more: true, cursor: "c#{calls}") })
      })

      overview = data(inspect_shop(scan_limit: 300), "products_overview")

      expect(overview).to include("scanned" => 300, "truncated" => true, "statuses" => { "ACTIVE" => 300 })
      expect(calls).to eq(2)
    end
  end

  describe "the sample" do
    it "falls back to the newest products when none carries the tag" do
      queries = []
      stub_shop("InspectProductSample" => lambda { |variables|
        queries << variables["query"]
        shopify_ok({ "products" => { "nodes" => variables["query"] ? [] : [ ShopifyHelpers::SAMPLE_PRODUCT ] } })
      })

      sample = data(inspect_shop, "product_sample")

      expect(queries).to eq([ "tag:SMM", nil ])
      expect(sample).to include("query" => nil, "products" => [ include("handle" => "elden-ring-malenia") ])
    end

    it "takes the number and the filter it is given" do
      stub_shop

      inspect_shop(sample: 3, sample_query: "vendor:'Example Studio'")

      expect(shopify_requests.find { |body| body["query"].include?("InspectProductSample") }["variables"]).to eq("first" => 3, "query" => "vendor:'Example Studio'")
    end

    it "can be left out, like the scan" do
      stub_shop

      report = inspect_shop(sample: 0, scan_limit: 0)

      expect(data(report, "product_sample")).to eq("query" => nil, "products" => [])
      expect(data(report, "products_overview")).to eq("scanned" => 0, "truncated" => false)
      expect(shopify_operations).not_to include("InspectProductSample", "InspectProductsOverview", "InspectProductCategory")
    end
  end
end
