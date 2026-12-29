# Stand-ins for Shopify's GraphQL Admin API. No spec reaches a shop: WebMock
# answers with bodies shaped like the API's.
module ShopifyHelpers
  SHOP = "test-shop.myshopify.com".freeze
  TOKEN = "shpat_test_00000000000000000000".freeze
  CLIENT_ID = "client-id-0000".freeze
  CLIENT_SECRET = "shpss_test_secret_0000".freeze
  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze

  def shopify_url(version = "2026-10") = "https://#{SHOP}/admin/api/#{version}/graphql.json"
  def shopify_token_url = "https://#{SHOP}/admin/oauth/access_token"

  def shopify_cost(requested: 12, actual: 10, available: 1_990, maximum: 2_000, restore: 100)
    { "requestedQueryCost" => requested, "actualQueryCost" => actual,
      "throttleStatus" => { "maximumAvailable" => maximum, "currentlyAvailable" => available, "restoreRate" => restore } }
  end

  def shopify_ok(data, cost: shopify_cost)
    { status: 200, body: JSON.generate({ "data" => data, "extensions" => { "cost" => cost } }), headers: JSON_HEADERS }
  end

  def shopify_failure(*errors, data: nil, cost: shopify_cost, include_data: false)
    body = { "errors" => errors, "extensions" => { "cost" => cost } }
    body["data"] = data if include_data
    { status: 200, body: JSON.generate(body), headers: JSON_HEADERS }
  end

  def shopify_throttled(requested: 500, available: 100, restore: 100)
    shopify_failure({ "message" => "Throttled", "extensions" => { "code" => "THROTTLED" } }, cost: shopify_cost(requested: requested, actual: nil, available: available, restore: restore))
  end

  def shopify_denied(field, scope)
    shopify_failure(
      { "message" => "Access denied for #{field} field. Required access: `#{scope}` access scope.", "path" => [ field ],
        "extensions" => { "code" => "ACCESS_DENIED", "requiredAccess" => "`#{scope}` access scope." } },
      data: nil, include_data: true
    )
  end

  # The JSON bodies the application sent, in order, and the tokens they carried.
  def shopify_requests = (@shopify_requests ||= [])
  def shopify_tokens = (@shopify_tokens ||= [])
  def shopify_operations = shopify_requests.map { |body| Shopify::Document.name(body["query"]) }

  # Answers the calls in the given order and repeats the last answer.
  def stub_shopify(*answers)
    queue = answers.dup
    stub_shopify_with { |_body| queue.size > 1 ? queue.shift : queue.first }
  end

  # Answers every call with what the block returns for the request body.
  def stub_shopify_with(version: "2026-10")
    stub_request(:post, shopify_url(version)).to_return do |request|
      body = JSON.parse(request.body)
      shopify_requests << body
      shopify_tokens << request.headers["X-Shopify-Access-Token"]
      yield body
    end
  end

  def stub_shopify_token(*answers)
    queue = answers.presence || [ shopify_token ]
    stub_request(:post, shopify_token_url).to_return { |_request| queue.size > 1 ? queue.shift : queue.first }
  end

  def shopify_token(value = "shpua_issued_token_1", expires_in: 86_399)
    { status: 200, body: JSON.generate({ "access_token" => value, "scope" => "read_products,read_inventory", "expires_in" => expires_in }), headers: JSON_HEADERS }
  end

  def static_token = Shopify::AccessToken.new(domain: SHOP, static_token: TOKEN, client_id: nil, client_secret: nil)

  def issued_token(**options)
    Shopify::AccessToken.new(domain: SHOP, static_token: nil, client_id: CLIENT_ID, client_secret: CLIENT_SECRET, **options)
  end

  def shopify_client(token: static_token, **options) = Shopify::Client.new(domain: SHOP, version: "2026-10", token: token, **options)

  # A whole shop for Shopify::Inspection: answers every query by the name
  # of its operation. overrides: operation name => response, or a lambda
  # that is given the variables.
  def stub_shop(overrides = {})
    stub_shopify_with do |body|
      name = Shopify::Document.name(body["query"])
      override = overrides[name]
      next override.respond_to?(:call) ? override.call(body["variables"].to_h) : override if override

      shopify_ok(FAKE_SHOP.fetch(name).call(body["variables"].to_h))
    end
  end

  def page(nodes, more: false, cursor: nil) = { "nodes" => nodes, "pageInfo" => { "hasNextPage" => more, "endCursor" => cursor } }
  module_function :page

  # One page of the shop's products as Shopify::Catalogue reads them: nodes
  # from catalogue_product. count: what the shop says it has in all.
  def shop_catalogue(nodes, more: false, cursor: nil, count: nodes.size, precision: "EXACT")
    { "productsCount" => { "count" => count, "precision" => precision }, "products" => page(nodes, more: more, cursor: cursor) }
  end
  module_function :shop_catalogue

  # vendor: the studio the title names, unless an example says another.
  def catalogue_product(id, title, vendor: Shopify::Likeness.title_studio(title).to_s, status: "ACTIVE")
    { "id" => "gid://shopify/Product/#{id}", "title" => title, "vendor" => vendor, "status" => status }
  end

  # --- the shop's inventory (Shopify::Inventory) -----------------------------

  STOCK_PLACE = { "id" => "gid://shopify/Location/11", "name" => "Main Warehouse", "isActive" => true }.freeze

  # One page of the shop's variants as Shopify::Inventory reads them: nodes
  # from inventory_variant. variants, products: what the shop says it has in
  # all. location: the stock location as the shop answers for it.
  def shop_inventory(nodes, more: false, cursor: nil, variants: nodes.size, products: nodes.filter_map { |node| node&.dig("product", "id") }.uniq.size,
                     precision: "EXACT", location: STOCK_PLACE)
    { "location" => location, "productsCount" => { "count" => products, "precision" => precision },
      "productVariantsCount" => { "count" => variants, "precision" => precision }, "productVariants" => page(nodes, more: more, cursor: cursor) }
  end
  module_function :shop_inventory

  # A variant of the stand-in shop with its product. level: what the
  # location has of it as [ available, on hand, committed ], nil where the
  # shop does not stock it there.
  def inventory_variant(id, product: id, title: "Made-up Saga - Hero #{product} | 1:6 Resin Statue | by Example Studio", vendor: "Example Studio", status: "ACTIVE",
                        handle: "made-up-hero-#{product}", sku: nil, options: { "Title" => "Default Title" }, policy: "DENY", tracked: true, position: 1, level: [ 2, 2, 0 ])
    quantities = level && Shopify::Inventory::QUANTITIES.zip(level).map { |name, quantity| { "name" => name, "quantity" => quantity } }
    {
      "id" => "gid://shopify/ProductVariant/#{id}", "sku" => sku, "position" => position, "inventoryPolicy" => policy,
      "selectedOptions" => options.map { |name, value| { "name" => name, "value" => value } },
      "product" => { "id" => "gid://shopify/Product/#{product}", "handle" => handle, "title" => title, "vendor" => vendor, "status" => status },
      "inventoryItem" => { "id" => "gid://shopify/InventoryItem/#{id}", "tracked" => tracked, "inventoryLevel" => quantities && { "quantities" => quantities } }
    }
  end
  module_function :inventory_variant

  FRANCHISE_ENTRIES = [
    { "id" => "gid://shopify/Metaobject/1", "handle" => "elden-ring", "displayName" => "Elden Ring", "updatedAt" => "2026-11-01T10:00:00Z",
      "fields" => [ { "key" => "name", "value" => "Elden Ring" }, { "key" => "full_name", "value" => nil } ] },
    { "id" => "gid://shopify/Metaobject/2", "handle" => "re-zero", "displayName" => "Re:Zero", "updatedAt" => "2026-11-02T10:00:00Z",
      "fields" => [ { "key" => "name", "value" => "Re:Zero" }, { "key" => "full_name", "value" => "Re:Zero - Starting Life in Another World" } ] }
  ].freeze

  SAMPLE_PRODUCT = {
    "id" => "gid://shopify/Product/9001", "title" => "Elden Ring - Malenia | 1:4 Resin Statue | by Example Studio", "handle" => "elden-ring-malenia",
    "status" => "ACTIVE", "vendor" => "Example Studio", "productType" => "Collectibles > Comics > Figurines", "tags" => [ "SMM" ],
    "templateSuffix" => "free-shipping-product", "createdAt" => "2026-11-20T08:00:00Z", "publishedAt" => "2026-11-20T09:00:00Z",
    "hasOnlyDefaultVariant" => false, "tracksInventory" => true, "totalInventory" => 2, "requiresSellingPlan" => false,
    "variantsCount" => { "count" => 1 }, "mediaCount" => { "count" => 8 },
    "variants" => { "nodes" => [ {
      "id" => "gid://shopify/ProductVariant/9101", "title" => "Regular / 1:4", "sku" => "example-studio-malenia-regular-1-to-4", "price" => "1520.00",
      "compareAtPrice" => nil, "position" => 1, "taxable" => true, "inventoryPolicy" => "DENY", "inventoryQuantity" => 2,
      "selectedOptions" => [ { "name" => "Edition", "value" => "Regular" }, { "name" => "Scale", "value" => "1:4" } ],
      "inventoryItem" => { "id" => "gid://shopify/InventoryItem/9201", "tracked" => true, "requiresShipping" => true, "unitCost" => { "amount" => "840.52", "currencyCode" => "EUR" } }
    } ] },
    "metafields" => { "nodes" => [
      { "namespace" => "custom", "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/1" },
      { "namespace" => "custom", "key" => "release_date", "type" => "date", "value" => "2027-09-30" }
    ] }
  }.freeze

  FAKE_SHOP = {
    "InspectShop" => ->(_) { { "shop" => {
      "id" => "gid://shopify/Shop/1", "name" => "HandsomeCake Test", "myshopifyDomain" => SHOP, "currencyCode" => "EUR", "ianaTimezone" => "Europe/Berlin",
      "taxesIncluded" => true, "weightUnit" => "KILOGRAMS", "plan" => { "publicDisplayName" => "Basic", "partnerDevelopment" => false, "shopifyPlus" => false }
    } } },
    "InspectScopes" => ->(_) { { "currentAppInstallation" => { "accessScopes" => Shopify::Scopes::INSPECTION.map { |handle| { "handle" => handle } } } } },
    "InspectLocations" => ->(_) { { "locations" => { "nodes" => [
      { "id" => "gid://shopify/Location/76340855113", "name" => "In Production", "isActive" => true, "fulfillsOnlineOrders" => true,
        "hasActiveInventory" => true, "isFulfillmentService" => false, "address" => { "formatted" => [ "Shenzhen", "China" ] } },
      { "id" => "gid://shopify/Location/2", "name" => "Germany", "isActive" => true, "fulfillsOnlineOrders" => true,
        "hasActiveInventory" => true, "isFulfillmentService" => false, "address" => { "formatted" => [ "Berlin", "Germany" ] } }
    ] } } },
    "InspectPublications" => ->(_) { { "publications" => { "nodes" => [
      { "id" => "gid://shopify/Publication/1", "autoPublish" => true, "supportsFuturePublishing" => true, "catalog" => { "id" => "gid://shopify/AppCatalog/1", "title" => "Online Store", "status" => "ACTIVE" } },
      { "id" => "gid://shopify/Publication/2", "autoPublish" => false, "supportsFuturePublishing" => false, "catalog" => { "id" => "gid://shopify/AppCatalog/2", "title" => "Shop", "status" => "ACTIVE" } }
    ] } } },
    "InspectLocales" => ->(_) { { "shopLocales" => [
      { "locale" => "en", "name" => "English", "primary" => true, "published" => true },
      { "locale" => "de", "name" => "German", "primary" => false, "published" => true },
      { "locale" => "fr", "name" => "French", "primary" => false, "published" => true },
      { "locale" => "it", "name" => "Italian", "primary" => false, "published" => false }
    ] } },
    "InspectMetafieldDefinitions" => lambda { |variables|
      definitions = if variables["ownerType"] == "PRODUCT"
        [
          { "id" => "gid://shopify/MetafieldDefinition/1", "name" => "Franchise", "namespace" => "custom", "key" => "franchise", "description" => nil,
            "pinnedPosition" => 1, "metafieldsCount" => 412, "type" => { "name" => "metaobject_reference", "category" => "REFERENCE" },
            "validations" => [ { "name" => "metaobject_definition_id", "type" => "metaobject_definition_id", "value" => "gid://shopify/MetaobjectDefinition/1" } ] },
          { "id" => "gid://shopify/MetafieldDefinition/2", "name" => "Release Date", "namespace" => "custom", "key" => "release_date", "description" => nil,
            "pinnedPosition" => 2, "metafieldsCount" => 390, "type" => { "name" => "date", "category" => "DATE_TIME" }, "validations" => [] }
        ]
      else
        [ { "id" => "gid://shopify/MetafieldDefinition/9", "name" => "Edition", "namespace" => "custom", "key" => "edition", "description" => nil,
            "pinnedPosition" => nil, "metafieldsCount" => 120, "type" => { "name" => "single_line_text_field", "category" => "TEXT" },
            "validations" => [ { "name" => "choices", "type" => "list.single_line_text_field", "value" => "[\"Regular\",\"Naughty\",\"A\",\"B\",\"C\",\"Combo\"]" } ] } ]
      end
      { "metafieldDefinitions" => page(definitions) }
    },
    "InspectMetaobjectDefinitions" => ->(_) { { "metaobjectDefinitions" => page([
      { "id" => "gid://shopify/MetaobjectDefinition/1", "type" => "franchise", "name" => "Franchise", "description" => nil, "displayNameKey" => "name", "metaobjectsCount" => 2,
        "fieldDefinitions" => [ { "key" => "name", "name" => "Name", "type" => { "name" => "single_line_text_field" } }, { "key" => "full_name", "name" => "Full name", "type" => { "name" => "single_line_text_field" } } ] },
      { "id" => "gid://shopify/MetaobjectDefinition/2", "type" => "studio", "name" => "Studio", "description" => nil, "displayNameKey" => "name", "metaobjectsCount" => 0,
        "fieldDefinitions" => [ { "key" => "name", "name" => "Name", "type" => { "name" => "single_line_text_field" } } ] }
    ]) } },
    "InspectMetaobjects" => ->(variables) { { "metaobjects" => page(variables["type"] == "franchise" ? FRANCHISE_ENTRIES : []) } },
    "InspectSellingPlanGroups" => lambda { |variables|
      groups = variables["query"] == "app_id:ALL" ? [ { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments", "merchantCode" => "partial-payments", "appId" => "seal-subscriptions", "summary" => "2 payments", "options" => [ "Deposit" ], "productsCount" => { "count" => 310 } } ] : []
      { "sellingPlanGroups" => { "nodes" => groups } }
    },
    "InspectSellingPlanGroup" => ->(variables) { { "sellingPlanGroup" => { "id" => variables["id"], "name" => "Partial Payments", "merchantCode" => "partial-payments", "appId" => "seal-subscriptions", "summary" => "2 payments", "options" => [ "Deposit" ], "productsCount" => { "count" => 310 } } } },
    "InspectProductsOverview" => ->(_) { { "products" => page([
      { "id" => "gid://shopify/Product/1", "status" => "ACTIVE", "vendor" => "Example Studio", "productType" => "Collectibles > Comics > Figurines", "templateSuffix" => "free-shipping-product", "tags" => [ "SMM", "Preorder" ] },
      { "id" => "gid://shopify/Product/2", "status" => "ACTIVE", "vendor" => "Other Studio", "productType" => "Collectibles > Comics > Figurines", "templateSuffix" => "free-shipping-product", "tags" => [ "SMM" ] },
      { "id" => "gid://shopify/Product/3", "status" => "DRAFT", "vendor" => "Example Studio", "productType" => "", "templateSuffix" => nil, "tags" => [] }
    ]) } },
    "InspectProductSample" => ->(_) { { "products" => { "nodes" => [ SAMPLE_PRODUCT ] } } },
    "InspectProductCategory" => ->(_) { { "product" => { "category" => { "id" => "gid://shopify/TaxonomyCategory/ae-2-1", "name" => "Figurines", "fullName" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles > Figurines" } } } },
    "InspectProductSellingPlans" => ->(_) { { "product" => { "sellingPlanGroupsCount" => { "count" => 1 }, "sellingPlanGroups" => { "nodes" => [ { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments", "appId" => "seal-subscriptions" } ] } } } },
    "InspectProductPublications" => ->(_) { { "product" => { "resourcePublicationsV2" => { "nodes" => [ { "isPublished" => true, "publishDate" => "2026-11-20T09:00:00Z", "publication" => { "id" => "gid://shopify/Publication/1" } } ] } } } },
    "InspectProductTranslations" => ->(variables) { { "product" => { "translations" => [ { "key" => "title", "value" => "Titel (#{variables['locale']})", "outdated" => false } ] } } },
    "InspectProductInventory" => ->(_) { { "product" => { "variants" => { "nodes" => [ { "id" => "gid://shopify/ProductVariant/9101", "inventoryItem" => { "inventoryLevels" => { "nodes" => [
      { "location" => { "id" => "gid://shopify/Location/76340855113", "name" => "In Production" }, "quantities" => [ { "name" => "available", "quantity" => 2 }, { "name" => "on_hand", "quantity" => 2 }, { "name" => "committed", "quantity" => 0 } ] }
    ] } } } ] } } } }
  }.freeze

  # --- the shop's references (Shopify::References) --------------------------

  def entry(id, handle, name) = { "id" => "gid://shopify/Metaobject/#{id}", "handle" => handle, "displayName" => name }
  module_function :entry

  def definition(id, key, type, name: key.humanize, points_to: nil, namespace: "hsmc_meta")
    validations = points_to ? [ { "name" => "metaobject_definition_id", "value" => "gid://shopify/MetaobjectDefinition/#{points_to}" } ] : []
    { "id" => "gid://shopify/MetafieldDefinition/#{id}", "name" => name, "namespace" => namespace, "key" => key, "type" => { "name" => type }, "validations" => validations }
  end
  module_function :definition

  REFERENCE_ENTRIES = {
    "franchise" => [ entry(101, "elden-ring", "Elden Ring"), entry(102, "re-zero", "Re:Zero"), entry(103, "death-note", "Deathnote") ],
    "vendor_manufacturer" => [ entry(201, "dragon-studio", "Dragon Studio"), entry(202, "prime-1-studio", "Prime 1 Studio") ],
    "scale" => [ entry(301, "sixth-scale", "1:6"), entry(302, "quarter-scale", "1:4") ],
    "edition" => [ entry(401, "regular", "Regular"), entry(402, "naughty", "Naughty") ],
    "shopify--color-pattern" => [ entry(501, "pink", "Pink"), entry(502, "purple-4", "Purple"), entry(503, "purple", "Purple") ],
    "warehouse_location" => [ entry(601, "in-production", "In Production"), entry(602, "warehouse-china", "Released in China"), entry(603, "warehouse-germany", "Warehouse Germany") ]
  }.freeze

  REFERENCE_TYPES = { 1 => "franchise", 2 => "vendor_manufacturer", 3 => "scale", 4 => "edition", 5 => "shopify--color-pattern", 6 => "warehouse_location", 7 => "background_images" }.freeze

  REFERENCE_DEFINITIONS = [
    definition(1, "franchise", "metaobject_reference", points_to: 1), definition(2, "manufacturer", "metaobject_reference", points_to: 2),
    definition(3, "scale", "list.metaobject_reference", points_to: 3), definition(4, "edition", "list.metaobject_reference", points_to: 4),
    definition(5, "color", "list.metaobject_reference", points_to: 5), definition(6, "warehouse_location", "metaobject_reference", points_to: 6),
    definition(7, "release_date", "date"), definition(8, "dimensions", "single_line_text_field"), definition(9, "edition_size", "single_line_text_field"),
    definition(10, "category", "single_line_text_field").merge("validations" => [ { "name" => "choices", "value" => "[\"Anime and Manga\",\"Computer Games\"]" } ]),
    definition(11, "custom_product", "boolean", namespace: "mm-google-shopping")
  ].freeze

  SEAL_GROUP = { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments", "merchantCode" => "Partial Payments", "appId" => "Seal Subscriptions" }.freeze

  # Shopify's standard category the owner chose (2026-12-11), as Shopify's
  # taxonomy names it (Shopify/product-taxonomy, dist/en/categories.txt).
  STANDARD_CATEGORY = { "id" => "gid://shopify/TaxonomyCategory/ae-2-2", "fullName" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" }.freeze

  def taxonomy_category(id, full_name) = { "id" => "gid://shopify/TaxonomyCategory/#{id}", "fullName" => full_name }
  module_function :taxonomy_category

  # What a search of the taxonomy for "Collectibles" answers: the category,
  # and before and after it categories whose full name starts with it or has
  # the word, which an exact match does not take.
  TAXONOMY_SEARCH = [
    taxonomy_category("ae-2-2-1", "Arts & Entertainment > Hobbies & Creative Arts > Collectibles > Autographs"),
    taxonomy_category("el-4-8-7-1-1", "Electronics > Communications > Telephony > Telephone Accessories > Phone Cards > Collectible Phone Cards"),
    taxonomy_category("ae-2-2-10", "Arts & Entertainment > Hobbies & Creative Arts > Collectibles > Sports Collectibles"),
    STANDARD_CATEGORY,
    taxonomy_category("ae-2-2-8", "Arts & Entertainment > Hobbies & Creative Arts > Collectibles > Scale Models")
  ].freeze

  FAKE_REFERENCES = {
    "ReferenceLocations" => ->(_) { { "locations" => { "nodes" => [
      { "id" => "gid://shopify/Location/11", "name" => "Main Warehouse", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false }
    ] } } },
    "ReferencePublications" => ->(_) { { "publications" => { "nodes" => [
      { "id" => "gid://shopify/Publication/21", "catalog" => { "title" => "Channel Catalog 21 for Online Store" } },
      { "id" => "gid://shopify/Publication/22", "catalog" => { "title" => "Channel Catalog 22 for Shop" } }
    ] } } },
    "ReferenceLocales" => ->(_) { { "shopLocales" => [
      { "locale" => "en", "name" => "English", "primary" => true, "published" => true }, { "locale" => "de", "name" => "German", "primary" => false, "published" => true },
      { "locale" => "fr", "name" => "French", "primary" => false, "published" => true }, { "locale" => "ja", "name" => "Japanese", "primary" => false, "published" => false }
    ] } },
    "ReferenceMetafieldDefinitions" => ->(_) { { "metafieldDefinitions" => page(REFERENCE_DEFINITIONS) } },
    "ReferenceMetaobjectDefinitions" => ->(_) { { "metaobjectDefinitions" => page(REFERENCE_TYPES.map { |id, type| { "id" => "gid://shopify/MetaobjectDefinition/#{id}", "type" => type, "name" => type.humanize } }) } },
    "ReferenceMetaobjects" => ->(variables) { { "metaobjects" => page(REFERENCE_ENTRIES.fetch(variables["type"], [])) } },
    # Elden Ring: mostly "Computer Games". Re:Zero: "Anime and Manga". Deathnote: no agreement.
    "ReferenceProductConventions" => ->(_) { { "products" => page([
      [ 101, "Computer Games" ], [ 101, "Computer Games" ], [ 101, "Anime and Manga" ], [ 102, "Anime and Manga" ],
      [ 103, "Anime and Manga" ], [ 103, "Computer Games" ], [ nil, "Other" ], [ 102, nil ]
    ].map { |franchise, category| {
      "franchise" => (franchise && { "value" => "gid://shopify/Metaobject/#{franchise}" }), "category" => (category && { "value" => category })
    } }) } },
    "ReferenceSellingPlanGroups" => ->(variables) { { "sellingPlanGroups" => { "nodes" => variables["query"] == "app_id:ALL" ? [ SEAL_GROUP ] : [] } } },
    "ReferenceStandardCategory" => ->(variables) { { "taxonomy" => { "categories" => page(variables["search"] == "Collectibles" ? TAXONOMY_SEARCH : []) } } },
    "ExistingVariants" => ->(_) { { "productVariants" => page([]) } },
    "ShopCatalogue" => ->(_) { shop_catalogue([]) },
    "ShopInventory" => ->(_) { shop_inventory([]) },
    "ExistingProduct" => ->(_) { { "product" => nil } },
    "LinkedProduct" => ->(_) { { "product" => nil } },
    "ProductState" => ->(_) { { "product" => nil } },
    "ProductStateMedia" => ->(_) { { "product" => nil } },
    "ProductStateStock" => ->(_) { { "product" => nil } },
    "ProductStateTranslations" => ->(_) { { "product" => nil } }
  }.freeze

  # --- a product the shop already has (Shopify::ProductState) ----------------

  SHOP_PRODUCT_ID = "gid://shopify/Product/7001".freeze

  def shop_variant(changes = {})
    {
      "id" => "gid://shopify/ProductVariant/7201", "sku" => nil, "price" => "600.00", "compareAtPrice" => nil, "inventoryPolicy" => "DENY",
      "selectedOptions" => [ { "name" => "Title", "value" => "Default Title" } ],
      "inventoryItem" => { "id" => "gid://shopify/InventoryItem/7301", "tracked" => true, "unitCost" => { "amount" => "322.52" } }
    }.merge(changes)
  end

  # An image as the shop reports it. A status other than READY is an image
  # the shop is not finished with (UPLOADED, PROCESSING) or gave up on (FAILED).
  def shop_image(number, status: "READY", errors: [])
    { "id" => "gid://shopify/MediaImage/#{7400 + number}", "status" => status, "mediaContentType" => "IMAGE", "mediaErrors" => errors }
  end
  module_function :shop_image

  # The images of a stand-in product: the ones it names ("media"), or as
  # many processed ones as it counts ("mediaCount").
  def shop_media(product) = product["media"] || Array.new(product.dig("mediaCount", "count").to_i) { |index| shop_image(index + 1) }
  module_function :shop_media

  # What the three queries of a product's state are answered with.
  def shop_state_node(product)
    shown = product["resourcePublicationsV2"]["nodes"].select { |node| node["isPublished"] && product["status"] == "ACTIVE" }
    product.merge("published" => page(shown.map { |node| node.slice("publication") }))
  end
  module_function :shop_state_node

  def shop_media_node(product) = { "media" => page(shop_media(product)) }
  module_function :shop_media_node

  # "stock" of a variant: [{ "locationId", "name" => "available", "quantity" }], as the creating call gives it.
  def shop_stock_node(product, location)
    variants = product["variants"]["nodes"].map do |variant|
      held = Array(variant["stock"]).detect { |row| row["locationId"] == location }
      { "id" => variant["id"], "inventoryItem" => { "inventoryLevel" => held && { "quantities" => [ { "name" => "available", "quantity" => held["quantity"] } ] } } }
    end
    { "variants" => page(variants) }
  end
  module_function :shop_stock_node

  # The Messmer of the specs as an earlier import left it in the shop, without
  # a standard category: the earlier import set none.
  # variants, metafields, groups and channels are given as plain lists;
  # media: the images, where their status matters (shop_image).
  def shop_product(variants: [ shop_variant ], metafields: [], groups: [], channels: [ "gid://shopify/Publication/21" ], **changes)
    {
      "id" => SHOP_PRODUCT_ID, "title" => "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio", "handle" => "elden-ring-messmer",
      "descriptionHtml" => "<p>The shop's own text.</p>", "status" => "ACTIVE", "vendor" => "Dragon Studio",
      "productType" => "Collectibles > Video Games > Figurines", "category" => nil, "tags" => [ "SMM" ], "templateSuffix" => "free-shipping-product",
      "mediaCount" => { "count" => 4 }, "options" => [ { "id" => "gid://shopify/ProductOption/7101", "name" => "Title" } ],
      "variants" => page(variants), "metafields" => page(metafields), "sellingPlanGroups" => page(groups),
      "resourcePublicationsV2" => page(channels.map { |id| { "isPublished" => true, "publication" => { "id" => id } } })
    }.merge(changes.stringify_keys)
  end

  # The answers for a product's state: the product, and per language
  # { "title" => …, "body_html" => …, "options" => { name => translation } }.
  def shop_product_answers(product, translations = {})
    {
      "ExistingProduct" => shopify_ok({ "product" => product&.slice("id", "title", "status") }),
      "LinkedProduct" => shopify_ok({ "product" => product&.slice("id") }),
      "ProductState" => shopify_ok({ "product" => product && shop_state_node(product) }),
      "ProductStateMedia" => shopify_ok({ "product" => product && shop_media_node(product) }),
      "ProductStateStock" => ->(variables) { shopify_ok({ "product" => product && shop_stock_node(product, variables["location"]) }) },
      "ProductStateTranslations" => lambda { |variables|
        texts = translations.fetch(variables["locale"], {})
        options = Array(product&.dig("options")).map do |option|
          name = texts.dig("options", option["name"])
          { "name" => option["name"], "translations" => name ? [ { "key" => "name", "value" => name } ] : [] }
        end
        shopify_ok({ "product" => product && { "translations" => texts.except("options").map { |key, value| { "key" => key, "value" => value } }, "options" => options } })
      }
    }
  end

  # A shop for Shopify::References and Shopify::ExistingProducts, answered
  # by operation name like stub_shop.
  def stub_shop_references(overrides = {})
    stub_shopify_with do |body|
      name = Shopify::Document.name(body["query"])
      override = overrides[name]
      next override.respond_to?(:call) ? override.call(body["variables"].to_h) : override if override

      shopify_ok(FAKE_REFERENCES.fetch(name).call(body["variables"].to_h))
    end
  end

  # The types the shop's metafields for edition, colour and scale point to,
  # as the stand-in shop's definitions name them.
  SHOP_VALUE_TYPES = { "edition" => [ 4, "edition" ], "color" => [ 5, "shopify--color-pattern" ], "scale" => [ 3, "scale" ] }.freeze

  # Stores editions, colours and scales as a reading of the shop's entries
  # would (Imports::ShopValues), beside what is stored already: the
  # definitions of hsmc_meta.edition, .color and .scale and their entries.
  # Nothing is sent.
  def store_shop_values(editions: %w[Regular], colours: [], scales: %w[1:6 1:4], read_at: Time.current)
    { "edition" => editions, "color" => colours, "scale" => scales }.each do |kind, names|
      id, type = SHOP_VALUE_TYPES.fetch(kind)
      definition = ShopReference.find_or_initialize_by(shop_id: "gid://shopify/MetafieldDefinition/#{id}")
      definition.update!(kind: "metafield_definition", name: kind.humanize, name_key: Shopify::References.key(kind), handle: "hsmc_meta.#{kind}",
                         data: { "type" => "list.metaobject_reference", "points_to" => type }, read_at: definition.read_at || read_at)
      names.each do |name|
        next if ShopReference.exists?(kind: "entry", reference_type: type, name_key: Shopify::References.key(name), handle: Imports::Names.slug(name))

        ShopReference.create!(kind: "entry", reference_type: type, shop_id: "gid://shopify/Metaobject/#{type}-#{Imports::Names.slug(name).presence || name}",
                              handle: Imports::Names.slug(name), name: name, name_key: Shopify::References.key(name), data: {}, read_at: read_at)
      end
    end
  end

  # Reads the stand-in shop into the database as the application would.
  def read_shop_references(overrides = {})
    stub_shop_references(overrides)
    Shopify::ReferenceSync.call(client: shopify_client)
  end
end
