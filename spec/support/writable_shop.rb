# A shop that can be written to, in memory: it takes the mutations of
# Shopify::Push, keeps what they set, and answers the queries that read a
# product back. Reading back from it is a real check of what was sent.
#
#   shop = WritableShop.new(self)        # answers every call of the stand-in
#   shop.refuse("SetMetafields", "Value is invalid")
#   shop.forget("Publish")               # accepted, and not kept
class WritableShop
  include ShopifyHelpers

  attr_reader :products, :entries, :mutations, :translations, :scopes

  def initialize(example, scopes: Shopify::Scopes::INSPECTION + Shopify::Scopes::WRITING + Shopify::Scopes::OPTIONAL, products: [])
    @example = example
    @scopes = scopes
    @products = products.to_h { |product| [ product["id"], product ] }
    @entries = []
    @mutations = []
    @translations = Hash.new { |hash, resource| hash[resource] = Hash.new { |inner, locale| inner[locale] = {} } }
    @refused = {}
    @forgotten = []
    @sequence = 8_000
    shop = self
    example.stub_shopify_with { |body| shop.answer(body) }
  end

  def refuse(operation, message, field: nil) = @refused[operation] = [ { "field" => field, "message" => message, "code" => "INVALID" } ]
  def forget(operation) = @forgotten << operation
  def product = products.values.sole
  def sent(operation) = mutations.select { |name, _| name == operation }.map(&:last)

  def answer(body)
    name = Shopify::Document.name(body["query"])
    variables = body["variables"].to_h
    written = Shopify::Document.operations(body["query"]).include?("mutation")
    @mutations << [ name, variables ] if written
    return shopify_ok({ payload(name) => { "userErrors" => @refused[name] } }) if written && @refused[name]
    return shopify_ok({ payload(name) => accepted(name, variables) }) if written && @forgotten.include?(name)

    shopify_ok(public_send(name.underscore, variables))
  end

  # --- queries ----------------------------------------------------------------

  def push_scopes(_) = { "currentAppInstallation" => { "accessScopes" => scopes.map { |handle| { "handle" => handle } } } }

  def push_entry_type(variables)
    { "metaobjectDefinitionByType" => {
      "type" => variables["type"], "displayNameKey" => "name", "capabilities" => { "publishable" => { "enabled" => true } },
      "fieldDefinitions" => [ { "key" => "name", "required" => false }, { "key" => "seo_description", "required" => false } ]
    } }
  end

  def push_translatable(variables)
    found = products[variables["id"]]
    content = found ? { "title" => found["title"], "body_html" => found["descriptionHtml"] } : { "name" => option(variables["id"])&.dig("name") }
    { "translatableResource" => { "translatableContent" => content.compact.map { |key, value| { "key" => key, "digest" => digest(value) } } } }
  end

  def existing_variants(_)
    { "productVariants" => { "nodes" => products.values.flat_map { |found| found["variants"]["nodes"].map { |variant| variant.slice("id", "sku").merge("product" => found.slice("id", "title", "status")) } } } }
  end

  def existing_products(_) = { "products" => { "nodes" => products.values.map { |found| found.slice("id", "title", "status") } } }
  def existing_product(variables) = { "product" => products[variables["id"]]&.slice("id", "title", "status") }
  def product_state(variables) = { "product" => products[variables["id"]] }

  def product_state_translations(variables)
    found = products[variables["id"]] or return { "product" => nil }
    texts = translations[found["id"]][variables["locale"]]
    {
      "product" => {
        "translations" => texts.map { |key, value| { "key" => key, "value" => value } },
        "options" => found["options"].map { |entry| { "name" => entry["name"], "translations" => translations[entry["id"]][variables["locale"]].map { |key, value| { "key" => key, "value" => value } } } }
      }
    }
  end

  # Everything else is the shop's references.
  def method_missing(name, *arguments)
    reference = ShopifyHelpers::FAKE_REFERENCES[name.to_s.camelize]
    return super unless reference

    data = reference.call(*arguments)
    data["metaobjects"]["nodes"] += entries.select { |entry| entry["type"] == arguments.first["type"] } if name == :reference_metaobjects
    data
  end

  def respond_to_missing?(name, include_private = false) = ShopifyHelpers::FAKE_REFERENCES.key?(name.to_s.camelize) || super

  # --- mutations ----------------------------------------------------------------

  def create_entry(variables)
    input = variables["metaobject"]
    name = input["fields"].first["value"]
    entry = { "id" => "gid://shopify/Metaobject/#{next_id}", "handle" => name.parameterize, "displayName" => name, "type" => input["type"], "status" => input.dig("capabilities", "publishable", "status") }
    entries << entry
    { "metaobjectCreate" => { "metaobject" => entry.slice("id", "handle", "displayName"), "userErrors" => [] } }
  end

  def create_product(variables)
    input = variables["input"]
    id = "gid://shopify/Product/#{next_id}"
    created = {
      "id" => id, "title" => input["title"], "handle" => input["title"].parameterize, "descriptionHtml" => input["descriptionHtml"], "status" => input["status"],
      "vendor" => input["vendor"], "productType" => input["productType"], "tags" => input["tags"], "templateSuffix" => input["templateSuffix"],
      "mediaCount" => { "count" => 0 }, "options" => input["productOptions"].map { |entry| { "id" => "gid://shopify/ProductOption/#{next_id}", "name" => entry["name"] } },
      "variants" => page(input["variants"].map { |variant| variant_node(variant) }),
      "metafields" => page(input["metafields"].map { |field| field.slice("key", "type", "value") }),
      "sellingPlanGroups" => page([]), "resourcePublicationsV2" => page([])
    }
    products[id] = created
    { "productSet" => { "product" => created.slice("id", "title", "status"), "userErrors" => [] } }
  end

  def update_product(variables)
    found = products.fetch(variables.dig("product", "id"))
    found.merge!(variables["product"].except("id"))
    found["mediaCount"] = { "count" => found.dig("mediaCount", "count") + Array(variables["media"]).size }
    { "productUpdate" => accepted("UpdateProduct", variables) }
  end

  def update_variants(variables)
    found = products.fetch(variables["productId"])
    variables["variants"].each do |input|
      variant = found["variants"]["nodes"].detect { |node| node["id"] == input["id"] }
      variant["sku"] = input.dig("inventoryItem", "sku") if input["inventoryItem"].key?("sku")
      variant["inventoryItem"]["unitCost"] = { "amount" => input.dig("inventoryItem", "cost") } if input["inventoryItem"].key?("cost")
    end
    { "productVariantsBulkUpdate" => accepted("UpdateVariants", variables) }
  end

  def set_metafields(variables)
    variables["metafields"].each do |field|
      nodes = products.fetch(field["ownerId"])["metafields"]["nodes"]
      nodes.reject! { |node| node["key"] == field["key"] }
      nodes << field.slice("key", "type", "value")
    end
    { "metafieldsSet" => accepted("SetMetafields", variables) }
  end

  # A translation is kept only when it names the digest of the text it translates.
  def register_translations(variables)
    known = push_translatable({ "id" => variables["resourceId"] }).dig("translatableResource", "translatableContent").to_h { |entry| [ entry["key"], entry["digest"] ] }
    stale = variables["translations"].reject { |translation| known[translation["key"]] == translation["translatableContentDigest"] }
    return { "translationsRegister" => { "userErrors" => stale.map { |translation| { "field" => [ translation["key"] ], "message" => "Translatable content hash is invalid", "code" => "INVALID_TRANSLATABLE_CONTENT" } } } } if stale.any?

    variables["translations"].each { |translation| translations[variables["resourceId"]][translation["locale"]][translation["key"]] = translation["value"] }
    { "translationsRegister" => accepted("RegisterTranslations", variables) }
  end

  def publish(variables)
    product = products.fetch(variables["id"])
    nodes = product["resourcePublicationsV2"]["nodes"]
    # As the shop does it: a draft is staged for a channel, not published there.
    variables["input"].each { |entry| nodes << { "isPublished" => product["status"] == "ACTIVE", "publication" => { "id" => entry["publicationId"] } } }
    { "publishablePublish" => accepted("Publish", variables) }
  end

  # Seal added the product to its group.
  def join_group(product_id, group) = products.fetch(product_id)["sellingPlanGroups"]["nodes"] << group

  private

  def next_id = (@sequence += 1)
  def digest(text) = Digest::SHA256.hexdigest(text.to_s)
  def option(id) = products.values.flat_map { |found| found["options"] }.detect { |entry| entry["id"] == id }
  def payload(name) = { "CreateEntry" => "metaobjectCreate", "CreateProduct" => "productSet", "UpdateProduct" => "productUpdate", "UpdateVariants" => "productVariantsBulkUpdate", "SetMetafields" => "metafieldsSet", "RegisterTranslations" => "translationsRegister", "Publish" => "publishablePublish" }.fetch(name)

  def accepted(name, variables)
    case name
    when "CreateProduct" then { "product" => { "id" => "gid://shopify/Product/#{next_id}", "title" => variables.dig("input", "title"), "status" => "DRAFT" }, "userErrors" => [] }
    when "CreateEntry" then { "metaobject" => { "id" => "gid://shopify/Metaobject/#{next_id}", "handle" => "new", "displayName" => variables.dig("metaobject", "fields", 0, "value") }, "userErrors" => [] }
    else { "userErrors" => [] }
    end
  end

  def variant_node(input)
    {
      "id" => "gid://shopify/ProductVariant/#{next_id}", "sku" => input["sku"], "price" => input["price"], "inventoryPolicy" => input["inventoryPolicy"],
      "selectedOptions" => input["optionValues"].map { |value| { "name" => value["optionName"], "value" => value["name"] } },
      "inventoryItem" => { "id" => "gid://shopify/InventoryItem/#{next_id}", "tracked" => input.dig("inventoryItem", "tracked"), "unitCost" => { "amount" => input.dig("inventoryItem", "cost") } },
      "stock" => input["inventoryQuantities"]
    }
  end
end
