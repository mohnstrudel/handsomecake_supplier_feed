module Shopify
  # A read-only look at how the shop is set up: what the import has to fit
  # into. Metafield definitions, metaobjects, locations, sales channels,
  # languages, selling plan groups, and how comparable products look.
  #
  # Every part is one or more queries of its own. A part that fails (a
  # missing access scope, a field this API version does not know) is
  # reported with its error and does not cost the other parts. Rejected
  # credentials end the inspection: nothing else could succeed.
  #
  # Nothing is written, in the shop or in the database. The result is a
  # Hash for Shopify::InspectionReport.
  class Inspection
    # Products the earlier import created carry this tag: they are the
    # comparable ones.
    SAMPLE_QUERY = "tag:SMM".freeze
    DEFINITION_LIMIT = 500
    ENTRY_LIMIT = 500
    PAGE = 100

    QUERIES = {
      shop: <<~GRAPHQL,
        query InspectShop {
          shop { id name myshopifyDomain currencyCode ianaTimezone taxesIncluded weightUnit plan { publicDisplayName partnerDevelopment shopifyPlus } }
        }
      GRAPHQL
      scopes: <<~GRAPHQL,
        query InspectScopes { currentAppInstallation { accessScopes { handle } } }
      GRAPHQL
      locations: <<~GRAPHQL,
        query InspectLocations {
          locations(first: 50, includeInactive: true) {
            nodes { id name isActive fulfillsOnlineOrders hasActiveInventory isFulfillmentService address { formatted } }
          }
        }
      GRAPHQL
      publications: <<~GRAPHQL,
        query InspectPublications {
          publications(first: 50) { nodes { id autoPublish supportsFuturePublishing catalog { id title status } } }
        }
      GRAPHQL
      locales: <<~GRAPHQL,
        query InspectLocales { shopLocales { locale name primary published } }
      GRAPHQL
      metafield_definitions: <<~GRAPHQL,
        query InspectMetafieldDefinitions($ownerType: MetafieldOwnerType!, $first: Int!, $after: String) {
          metafieldDefinitions(ownerType: $ownerType, first: $first, after: $after) {
            nodes {
              id name namespace key description pinnedPosition metafieldsCount
              type { name category }
              validations { name type value }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      metaobject_definitions: <<~GRAPHQL,
        query InspectMetaobjectDefinitions($first: Int!, $after: String) {
          metaobjectDefinitions(first: $first, after: $after) {
            nodes { id type name description displayNameKey metaobjectsCount fieldDefinitions { key name type { name } } }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      metaobjects: <<~GRAPHQL,
        query InspectMetaobjects($type: String!, $first: Int!, $after: String) {
          metaobjects(type: $type, first: $first, after: $after) {
            nodes { id handle displayName updatedAt fields { key value } }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      selling_plan_groups: <<~GRAPHQL,
        query InspectSellingPlanGroups($query: String) {
          sellingPlanGroups(first: 50, query: $query) { nodes { id name merchantCode appId summary options productsCount { count } } }
        }
      GRAPHQL
      selling_plan_group: <<~GRAPHQL,
        query InspectSellingPlanGroup($id: ID!) {
          sellingPlanGroup(id: $id) { id name merchantCode appId summary options productsCount { count } }
        }
      GRAPHQL
      products_overview: <<~GRAPHQL,
        query InspectProductsOverview($first: Int!, $after: String) {
          products(first: $first, after: $after, sortKey: ID) {
            nodes { id status vendor productType templateSuffix tags }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      product_sample: <<~GRAPHQL,
        query InspectProductSample($first: Int!, $query: String) {
          products(first: $first, query: $query, sortKey: CREATED_AT, reverse: true) {
            nodes {
              id title handle status vendor productType tags templateSuffix createdAt publishedAt
              hasOnlyDefaultVariant tracksInventory totalInventory requiresSellingPlan
              variantsCount { count }
              mediaCount { count }
              variants(first: 10) {
                nodes {
                  id title sku price compareAtPrice position taxable inventoryPolicy inventoryQuantity
                  selectedOptions { name value }
                  inventoryItem { id tracked requiresShipping unitCost { amount currencyCode } }
                }
              }
              metafields(first: 40) { nodes { namespace key type value } }
            }
          }
        }
      GRAPHQL
      product_category: <<~GRAPHQL,
        query InspectProductCategory($id: ID!) { product(id: $id) { category { id name fullName } } }
      GRAPHQL
      product_selling_plans: <<~GRAPHQL,
        query InspectProductSellingPlans($id: ID!) {
          product(id: $id) { sellingPlanGroupsCount { count } sellingPlanGroups(first: 10) { nodes { id name appId } } }
        }
      GRAPHQL
      product_publications: <<~GRAPHQL,
        query InspectProductPublications($id: ID!) {
          product(id: $id) { resourcePublicationsV2(first: 50, onlyPublished: false) { nodes { isPublished publishDate publication { id } } } }
        }
      GRAPHQL
      product_translations: <<~GRAPHQL,
        query InspectProductTranslations($id: ID!, $locale: String!) {
          product(id: $id) { translations(locale: $locale) { key value outdated } }
        }
      GRAPHQL
      product_inventory: <<~GRAPHQL
        query InspectProductInventory($id: ID!) {
          product(id: $id) {
            variants(first: 10) {
              nodes {
                id
                inventoryItem {
                  inventoryLevels(first: 10) {
                    nodes { location { id name } quantities(names: ["available", "on_hand", "committed"]) { name quantity } }
                  }
                }
              }
            }
          }
        }
      GRAPHQL
    }.freeze

    def initialize(client: Client.new, sample: 5, sample_query: SAMPLE_QUERY, scan_limit: 2_000, selling_plan_group: nil, now: Time.current)
      @client = client
      @sample = sample.to_i.clamp(0, 10)
      @sample_query = sample_query.to_s.strip.presence
      @scan_limit = scan_limit.to_i.clamp(0, 20_000)
      @selling_plan_group = selling_plan_group.to_s.strip.presence
      @now = now
      @queries = 0
    end

    def call
      sections = {}
      sections["shop"] = section { ask(:shop)["shop"] }
      sections["access_scopes"] = section { access_scopes }
      sections["locations"] = section { ask(:locations).dig("locations", "nodes") }
      sections["publications"] = section { ask(:publications).dig("publications", "nodes") }
      sections["locales"] = section { ask(:locales)["shopLocales"] }
      sections["product_metafields"] = section { metafield_definitions("PRODUCT") }
      sections["variant_metafields"] = section { metafield_definitions("PRODUCTVARIANT") }
      sections["metaobject_definitions"] = section { list(:metaobject_definitions, "metaobjectDefinitions", limit: DEFINITION_LIMIT) }
      sections["metaobjects"] = metaobjects(sections["metaobject_definitions"])
      sections["selling_plan_groups"] = section { selling_plan_groups }
      sections["products_overview"] = section { products_overview }
      sections["product_sample"] = section { product_sample(sections["locales"]) }

      {
        "generated_at" => @now.utc.iso8601, "shop_domain" => @client.domain, "api_version" => @client.version,
        "read_only" => @client.read_only?, "queries" => @queries, "sections" => sections
      }
    end

    private

    # { "ok" => true, "data" => … } or { "ok" => false, "error" => … }
    def section
      { "ok" => true, "data" => yield }
    rescue AccessDeniedError, GraphqlError, RequestError => e
      { "ok" => false, "error" => "#{e.class.name.demodulize}: #{e.message}" }
    end

    def ask(name, variables = {})
      @queries += 1
      @client.query(QUERIES.fetch(name), variables).data.to_h
    end

    # Every node of a connection, page by page, up to a limit.
    # { "items" => [ … ], "truncated" => true when there are more }
    def list(name, root, limit:, variables: {})
      items = []
      after = nil
      more = false
      loop do
        connection = ask(name, variables.merge("first" => [ PAGE, limit - items.size ].min, "after" => after))[root].to_h
        items.concat(Array(connection["nodes"]))
        more = connection.dig("pageInfo", "hasNextPage") == true
        after = connection.dig("pageInfo", "endCursor")
        break if !more || after.nil? || items.size >= limit
      end
      { "items" => items, "truncated" => more }
    end

    def access_scopes
      granted = ask(:scopes).dig("currentAppInstallation", "accessScopes").to_a.filter_map { |scope| scope["handle"] }.sort
      {
        "granted" => granted,
        "missing_for_inspection" => Scopes.missing(Scopes::INSPECTION, granted),
        "missing_for_import" => Scopes.missing(Scopes::IMPORT, granted),
        "missing_optional" => Scopes.missing(Scopes::OPTIONAL, granted),
        "missing_for_stock" => Scopes.missing(Scopes::STOCK, granted)
      }
    end

    def metafield_definitions(owner_type)
      list(:metafield_definitions, "metafieldDefinitions", limit: DEFINITION_LIMIT, variables: { "ownerType" => owner_type })
    end

    # The entries of every metaobject type, each type a part of its own:
    # { "franchise" => { "ok" => true, "data" => { "items" => … } }, … }
    def metaobjects(definitions)
      return {} unless definitions["ok"]

      definitions.dig("data", "items").to_h do |definition|
        type = definition["type"]
        entries = section do
          result = list(:metaobjects, "metaobjects", limit: ENTRY_LIMIT, variables: { "type" => type })
          result.merge("items" => result["items"].map { |entry| entry.merge("fields" => Array(entry["fields"]).to_h { |field| [ field["key"], field["value"] ] }) })
        end
        [ type, entries ]
      end
    end

    # What the app can see of selling plan groups: its own, those of every
    # app, and the one group that was asked for by ID. Each is tried by
    # itself, because which of them an app may read is what is in question.
    def selling_plan_groups
      result = {
        "own" => section { ask(:selling_plan_groups, { "query" => nil }).dig("sellingPlanGroups", "nodes") },
        "all_apps" => section { ask(:selling_plan_groups, { "query" => "app_id:ALL" }).dig("sellingPlanGroups", "nodes") }
      }
      if @selling_plan_group
        result["requested"] = section { { "id" => @selling_plan_group, "group" => ask(:selling_plan_group, { "id" => @selling_plan_group })["sellingPlanGroup"] } }
      end
      result
    end

    def products_overview
      return { "scanned" => 0, "truncated" => false } if @scan_limit.zero?

      products = []
      after = nil
      more = false
      loop do
        connection = ask(:products_overview, { "first" => [ 250, @scan_limit - products.size ].min, "after" => after })["products"].to_h
        products.concat(Array(connection["nodes"]))
        more = connection.dig("pageInfo", "hasNextPage") == true
        after = connection.dig("pageInfo", "endCursor")
        break if !more || after.nil? || products.size >= @scan_limit
      end

      {
        "scanned" => products.size, "truncated" => more,
        "statuses" => tally(products) { |product| product["status"] },
        "product_types" => tally(products) { |product| product["productType"].presence || "(none)" },
        "template_suffixes" => tally(products) { |product| product["templateSuffix"].presence || "(default)" },
        "vendors" => tally(products, top: 60) { |product| product["vendor"].presence || "(none)" },
        "tags" => tally(products.flat_map { |product| Array(product["tags"]) }, top: 60) { |tag| tag }
      }
    end

    # Most frequent first: { "Figurines" => 412, … }
    def tally(items, top: nil)
      counts = items.map { |item| yield item }.tally.sort_by { |value, count| [ -count, value.to_s ] }
      (top ? counts.first(top) : counts).to_h
    end

    def product_sample(locales)
      return { "query" => nil, "products" => [] } if @sample.zero?

      query = @sample_query
      products = ask(:product_sample, { "first" => @sample, "query" => query }).dig("products", "nodes").to_a
      if products.empty? && query
        # No product carries the tag: the newest products are looked at instead.
        query = nil
        products = ask(:product_sample, { "first" => @sample, "query" => nil }).dig("products", "nodes").to_a
      end

      languages = locales["ok"] ? locales["data"].to_a.select { |locale| locale["published"] && !locale["primary"] }.map { |locale| locale["locale"] } : []
      { "query" => query, "products" => products.map { |product| product.merge("details" => details(product["id"], languages)) } }
    end

    # What needs scopes of its own, each asked by itself: one missing scope
    # must not hide the rest of a product.
    def details(id, languages)
      {
        "category" => section { ask(:product_category, { "id" => id }).dig("product", "category") },
        "selling_plan_groups" => section { ask(:product_selling_plans, { "id" => id })["product"] },
        "publications" => section { ask(:product_publications, { "id" => id }).dig("product", "resourcePublicationsV2", "nodes") },
        "inventory" => section { ask(:product_inventory, { "id" => id }).dig("product", "variants", "nodes") },
        "translations" => languages.to_h do |language|
          [ language, section { ask(:product_translations, { "id" => id, "locale" => language }).dig("product", "translations") } ]
        end
      }
    end
  end
end
