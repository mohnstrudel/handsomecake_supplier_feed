module Shopify
  # The documents that change the shop, and what is put into them. Building
  # an input changes nothing: Shopify::Push sends these, and only through a
  # client that was built to write.
  #
  # The shapes were read from the schema of API version 2026-10
  # (introspection, 2026-12-08; the status of a product on 2026-12-10; the
  # category of productSet from the reference of that version, 2026-12-11).
  # Raising the version means reading them again.
  module Mutations
    CREATE_ENTRY = <<~GRAPHQL.freeze
      mutation CreateEntry($metaobject: MetaobjectCreateInput!) {
        metaobjectCreate(metaobject: $metaobject) { metaobject { id handle displayName } userErrors { field message code } }
      }
    GRAPHQL
    # Without an identifier productSet creates. It is never used for a
    # product the shop has: there it would replace the lists it is given.
    CREATE_PRODUCT = <<~GRAPHQL.freeze
      mutation CreateProduct($input: ProductSetInput!) {
        productSet(input: $input, synchronous: true) {
          product { id title status variants(first: 100) { nodes { id sku inventoryItem { id } } } }
          userErrors { field message code }
        }
      }
    GRAPHQL
    # Fields a product lacks, its images, and the status of a draft the
    # import created (Shopify::Push#activation): ProductUpdateInput.status.
    UPDATE_PRODUCT = <<~GRAPHQL.freeze
      mutation UpdateProduct($product: ProductUpdateInput!, $media: [CreateMediaInput!]) {
        productUpdate(product: $product, media: $media) { product { id } userErrors { field message } }
      }
    GRAPHQL
    # The price, cost and SKU of variants a product has, and the compare-at
    # price of a discount (a maintenance run, Shopify::Maintenance):
    # ProductVariantsBulkInput.compareAtPrice, a decimal, and null to remove
    # it. That field and its null were taken from Shopify's reference for
    # #14, not read from the schema of 2026-10 as the rest; the reading side
    # (ProductVariant.compareAtPrice) ran against the shop. A field the
    # schema did not have would fail the whole call before anything is
    # written, and a null that removed nothing shows in the read-back.
    UPDATE_VARIANTS = <<~GRAPHQL.freeze
      mutation UpdateVariants($productId: ID!, $variants: [ProductVariantsBulkInput!]!) {
        productVariantsBulkUpdate(productId: $productId, variants: $variants) { productVariants { id sku } userErrors { field message code } }
      }
    GRAPHQL
    # The stock of one inventory item at one location, as a compare-and-set
    # (a maintenance run, Shopify::Maintenance). Read from the schema of
    # 2026-10: changeFromQuantity is required there and makes the shop refuse
    # the write (CHANGE_FROM_QUANTITY_STALE) when its number is not the one
    # the run read; the idempotency key is required as well.
    SET_STOCK = <<~GRAPHQL.freeze
      mutation SetStock($input: InventorySetQuantitiesInput!, $key: String!) {
        inventorySetQuantities(input: $input) @idempotent(key: $key) {
          inventoryAdjustmentGroup { id }
          userErrors { field message code }
        }
      }
    GRAPHQL
    SET_METAFIELDS = <<~GRAPHQL.freeze
      mutation SetMetafields($metafields: [MetafieldsSetInput!]!) {
        metafieldsSet(metafields: $metafields) { metafields { key } userErrors { field message code } }
      }
    GRAPHQL
    REGISTER_TRANSLATIONS = <<~GRAPHQL.freeze
      mutation RegisterTranslations($resourceId: ID!, $translations: [TranslationInput!]!) {
        translationsRegister(resourceId: $resourceId, translations: $translations) { translations { key locale } userErrors { field message code } }
      }
    GRAPHQL
    PUBLISH = <<~GRAPHQL.freeze
      mutation Publish($id: ID!, $input: [PublicationInput!]!) {
        publishablePublish(id: $id, input: $input) { userErrors { field message } }
      }
    GRAPHQL

    # What a write reads first.
    GRANTED_SCOPES = <<~GRAPHQL.freeze
      query PushScopes { currentAppInstallation { accessScopes { handle } } }
    GRAPHQL
    ENTRY_TYPE = <<~GRAPHQL.freeze
      query PushEntryType($type: String!) {
        metaobjectDefinitionByType(type: $type) { type displayNameKey capabilities { publishable { enabled } } fieldDefinitions { key required } }
      }
    GRAPHQL
    # What the creation of a franchise's entry reads besides
    # (Franchises::ShopEntry, #115): every entry of the type, anew and to
    # the last page, and afterwards the entry it created. The list is the
    # one the references read; QueryRoot.metaobject(id:) was taken from
    # Shopify's reference of 2026-10 on 2026-12-23 and is not run against
    # the shop yet.
    ENTRIES = <<~GRAPHQL.freeze
      query PushEntries($type: String!, $first: Int!, $after: String) {
        metaobjects(type: $type, first: $first, after: $after) { nodes { id handle displayName } pageInfo { hasNextPage endCursor } }
      }
    GRAPHQL
    ENTRY = <<~GRAPHQL.freeze
      query PushEntry($id: ID!) { metaobject(id: $id) { id handle type displayName } }
    GRAPHQL
    TRANSLATABLE = <<~GRAPHQL.freeze
      query PushTranslatable($id: ID!) { translatableResource(resourceId: $id) { translatableContent { key digest } } }
    GRAPHQL

    ALL = [ CREATE_ENTRY, CREATE_PRODUCT, UPDATE_PRODUCT, UPDATE_VARIANTS, SET_STOCK, SET_METAFIELDS, REGISTER_TRANSLATIONS, PUBLISH ].freeze
    # The value of a metafield that points at an entry which does not exist
    # yet. It appears in a dry run only.
    PENDING = "(the new entry)".freeze

    module_function

    # A new entry with its name and nothing else. definition: the answer to
    # ENTRY_TYPE. An entry that can be published is created visible, or the
    # product would point at a draft.
    def entry_input(type, name, definition)
      input = { "type" => type, "fields" => [ { "key" => definition["displayNameKey"], "value" => name } ] }
      input["capabilities"] = { "publishable" => { "status" => "ACTIVE" } } if definition.dig("capabilities", "publishable", "enabled")
      input
    end

    # The whole new product: a draft with its options, variants, starting
    # stock and metafields, and Shopify's standard category by its ID
    # (ProductSetInput.category, an ID of a TaxonomyCategory in 2026-10).
    # Images, translations, sales channels and the instalment plan follow
    # as what the product then lacks.
    def product_input(plan)
      product = plan.product
      names = plan.variants.first.to_h["options"].to_h.keys
      options = names.map { |name| { "name" => name, "values" => plan.variants.map { |row| row["options"][name] }.uniq.map { |value| { "name" => value } } } }
      {
        "title" => product["title"], "descriptionHtml" => product["descriptionHtml"], "vendor" => product["vendor"], "productType" => product["productType"],
        "category" => product.dig("category", "id"), "tags" => product["tags"], "templateSuffix" => product["templateSuffix"], "status" => ProductPlan::STATUS,
        "productOptions" => options.presence || [ { "name" => ProductState::DEFAULT_OPTION, "values" => [ { "name" => ProductState::DEFAULT_VALUE } ] } ],
        "variants" => plan.variants.map { |row| variant_input(row, names, plan.stock_location) },
        "metafields" => plan.metafields.map { |field| field.slice("namespace", "key", "type").merge("value" => metafield_value(field)) }
      }.compact
    end

    # The starting stock is part of the creating call and of no other: a
    # product that exists is never given stock again.
    def variant_input(row, names, location)
      values = names.map { |name| { "optionName" => name, "name" => row["options"][name] } }
      {
        "optionValues" => values.presence || [ { "optionName" => ProductState::DEFAULT_OPTION, "name" => ProductState::DEFAULT_VALUE } ],
        "sku" => row["sku"], "price" => row["price"], "inventoryPolicy" => row["inventoryPolicy"],
        "inventoryItem" => { "tracked" => row["tracked"], "cost" => row["cost"] }.compact,
        "inventoryQuantities" => [ { "locationId" => location["id"], "name" => "available", "quantity" => row["quantity"] } ]
      }
    end

    # A metafield's value as the API takes it: text, a list as JSON.
    def metafield_value(field)
      return PENDING if field["pending"] && field["value"].nil?

      field["value"].is_a?(Array) ? JSON.generate(field["value"]) : field["value"].to_s
    end

    def media_input(media) = media.map { |image| { "originalSource" => image["url"], "alt" => image["alt"], "mediaContentType" => "IMAGE" } }
  end
end
