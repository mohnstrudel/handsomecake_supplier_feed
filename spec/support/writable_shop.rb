# A shop that can be written to, in memory: it takes the mutations of
# Shopify::Push, keeps what they set, and answers the queries that read a
# product back. Reading back from it is a real check of what was sent.
#
#   shop = WritableShop.new(self)        # answers every call of the stand-in
#   shop.refuse("SetMetafields", "Value is invalid")
#   shop.forget("Publish")               # accepted, and not kept
#   shop.images_arrive("PROCESSING", become: "READY", after: 2)   # as the shop processes what it took
#   shop.lose_stock!                     # the creating call is accepted, and no stock is kept
#   shop.lose_category!                  # the creating call is accepted, and no category is kept
#   shop.hold_back("gid://shopify/Publication/22")   # a channel that does not show an active product yet
#   shop.stock!("dragon-studio-messmer", 5)          # the stock of a variant, as a person set it in the shop
#   shop.sell("dragon-studio-messmer")               # a sale
#   shop.sell_before_write("dragon-studio-messmer")  # a sale between the run's reading and its write
#   shop.on("CreateProduct") { raise SignalException, "TERM" }   # what happens once the shop took an operation
#   shop.respond("CreateEntry", status: 500, body: "")           # an answer instead, and the operation is not carried out
#   shop.add_entry("franchise", "Sakamoto Days")                 # an entry a person created in the shop
#   shop.required_fields = %w[collection]                        # what a new entry must carry besides its name
#   shop.rewrite = ->(html) { html.delete("\n") }              # how the shop writes a description's HTML when it saves it
class WritableShop
  include ShopifyHelpers

  # When a stock level the stand-in was given without a time last changed.
  STOCK_SINCE = "2026-12-01T09:00:00Z".freeze

  # uncounted: how many more products the shop counts than its list gives,
  # so that no reading of its products is complete.
  attr_accessor :uncounted
  # unlisted: the IDs of products the shop has and its list lacks, as if a
  # product were listed some time after its creation.
  attr_reader :unlisted
  attr_reader :products, :entries, :mutations, :translations, :scopes
  # The fields the shop requires of a new entry besides its name, and the
  # field that names an entry (nil: the type has none).
  attr_accessor :required_fields, :name_field
  attr_writer :rewrite
  # The translations of a text that changed since: [resource, locale, key].
  attr_reader :outdated

  def initialize(example, scopes: Shopify::Scopes::INSPECTION + Shopify::Scopes::WRITING + Shopify::Scopes::OPTIONAL, products: [])
    @example = example
    @scopes = scopes
    @products = products.to_h { |product| [ product["id"], product ] }
    @uncounted = 0
    @unlisted = []
    @entries = []
    @mutations = []
    @translations = Hash.new { |hash, resource| hash[resource] = Hash.new { |inner, locale| inner[locale] = {} } }
    @outdated = Set.new
    @rewrite = :itself.to_proc
    @refused = {}
    @forgotten = []
    @arriving = { status: "READY" }
    @stock_lost = false
    @category_lost = false
    @held_back = []
    @sales_before_write = []
    @hooks = {}
    @responses = {}
    @required_fields = []
    @name_field = "name"
    @clock = Time.utc(2026, 12, 2, 9)
    @sequence = 8_000
    shop = self
    example.stub_shopify_with { |body| shop.answer(body) }
  end

  def refuse(operation, message, field: nil) = @refused[operation] = [ { "field" => field, "message" => message, "code" => "INVALID" } ]
  def forget(operation) = @forgotten << operation
  # The shop takes the operation again, after a refusal.
  def accept(operation) = @refused.delete(operation)
  # Called with the variables after the shop answered the operation, before
  # the answer arrives: a person presses a button, the dyno gets a signal.
  def on(operation, &block) = @hooks[operation] = block
  # Answers an operation with this response, or with what the block gives
  # for the variables, and does not carry it out (nil: as usual again).
  def respond(operation, response = nil, &block) = @responses[operation] = block || (response && ->(_variables) { response })

  # An entry of the shop a person created there: the references have it
  # from their next reading on.
  def add_entry(type, name, handle: name.parameterize)
    entry = { "id" => "gid://shopify/Metaobject/#{next_id}", "handle" => handle, "displayName" => name, "type" => type, "status" => "ACTIVE" }
    entries << entry
    entry
  end

  def lose_stock! = @stock_lost = true
  def lose_category! = @category_lost = true
  def hold_back(channel) = @held_back << channel

  # The status an image has when the shop took it, what it becomes, and
  # after how many readings of the product's images.
  def images_arrive(status, become: nil, after: 1) = @arriving = { status: status, become: become, readings: after }
  def product = products.values.sole
  def sent(operation) = mutations.select { |name, _| name == operation }.map(&:last)

  def answer(body)
    name = Shopify::Document.name(body["query"])
    variables = body["variables"].to_h
    written = Shopify::Document.operations(body["query"]).include?("mutation")
    @mutations << [ name, variables ] if written
    return @responses[name].call(variables) if @responses[name]
    return shopify_ok({ payload(name) => { "userErrors" => @refused[name] } }) if written && @refused[name]
    answered = if written && @forgotten.include?(name)
      shopify_ok({ payload(name) => accepted(name, variables) })
    else
      shopify_ok(public_send(name.underscore, variables))
    end
    @hooks[name]&.call(variables)
    answered
  end

  # --- queries ----------------------------------------------------------------

  def push_scopes(_) = { "currentAppInstallation" => { "accessScopes" => scopes.map { |handle| { "handle" => handle } } } }

  def push_entry_type(variables)
    { "metaobjectDefinitionByType" => {
      "type" => variables["type"], "displayNameKey" => name_field, "capabilities" => { "publishable" => { "enabled" => true } },
      "fieldDefinitions" => [ { "key" => "name", "required" => false }, { "key" => "seo_description", "required" => false } ] +
                            required_fields.map { |key| { "key" => key, "required" => true } }
    } }
  end

  # Every entry of a type as the shop has it now, on one page: what a
  # reading of the references gives, and what was created since.
  def push_entries(variables) = { "metaobjects" => page(entries_of(variables["type"]).map { |entry| entry.slice("id", "handle", "displayName") }) }
  def push_entry(variables) = { "metaobject" => all_entries.detect { |entry| entry["id"] == variables["id"] }&.slice("id", "handle", "type", "displayName") }

  def push_translatable(variables)
    found = products[variables["id"]]
    content = found ? { "title" => found["title"], "body_html" => found["descriptionHtml"] } : { "name" => option(variables["id"])&.dig("name") }
    { "translatableResource" => { "translatableContent" => content.compact.map { |key, value| { "key" => key, "digest" => digest(value) } } } }
  end

  # The three queries of Shopify::ReleasedLines.
  def push_description(variables) = { "product" => products[variables["id"]]&.slice("descriptionHtml") }

  def push_description_translation(variables)
    id, locale = variables.values_at("id", "locale")
    { "product" => products[id] && { "translations" => translations[id][locale].map { |key, value| { "key" => key, "value" => value, "outdated" => outdated.include?([ id, locale, key ]) } } } }
  end

  def push_description_content(variables)
    value = products[variables["id"]]&.dig("descriptionHtml")
    { "translatableResource" => { "translatableContent" => [ { "key" => "body_html", "value" => value, "digest" => digest(value) } ] } }
  end

  def existing_variants(_)
    { "productVariants" => page(products.values.flat_map { |found| found["variants"]["nodes"].map { |variant| variant.slice("id", "sku").merge("product" => found.slice("id", "title", "status")) } }) }
  end

  # Answers ShopCatalogue: every listed product, on one page.
  def shop_catalogue(_)
    listed = products.except(*unlisted).values.map { |found| found.slice("id", "title", "vendor", "status") }
    super(listed, count: listed.size + uncounted)
  end
  def existing_product(variables) = { "product" => products[variables["id"]]&.slice("id", "title", "status") }
  # Answers WarehousePlaces (Shopify::WarehousePlace.read).
  def warehouse_places(variables)
    { "nodes" => variables["ids"].map { |id| products[id] && { "id" => id, "metafield" => (place_of(id) && { "value" => place_of(id) }) } } }
  end
  # Every metafield is read with the digest of its value, which a write may name (set_metafields).
  def linked_product(variables) = { "product" => products[variables["id"]]&.slice("id") }

  def product_state(variables)
    found = products[variables["id"]] or return { "product" => nil }
    node = shop_state_node(found)
    { "product" => node.merge("metafields" => node["metafields"].merge("nodes" => node["metafields"]["nodes"].map { |field| field.merge("compareDigest" => digest(field["value"])) })) }
  end

  def product_state_media(variables)
    found = products[variables["id"]] or return { "product" => nil }
    answer = { "product" => shop_media_node(found).deep_dup }
    process_images(found)
    answer
  end

  def product_state_stock(variables) = { "product" => products[variables["id"]]&.then { |found| shop_stock_node(found, variables["location"]) } }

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
      "vendor" => input["vendor"], "productType" => input["productType"], "category" => (taxonomy_node(input["category"]) unless @category_lost),
      "tags" => input["tags"], "templateSuffix" => input["templateSuffix"],
      "mediaCount" => { "count" => 0 }, "options" => input["productOptions"].map { |entry| { "id" => "gid://shopify/ProductOption/#{next_id}", "name" => entry["name"] } },
      "variants" => page(input["variants"].map { |variant| variant_node(variant) }),
      "metafields" => page(input["metafields"].map { |field| field.slice("key", "type", "value") }),
      "sellingPlanGroups" => page([]), "resourcePublicationsV2" => page([])
    }
    products[id] = created
    # The answer names the variants it made, as the shop's does.
    variants = created["variants"]["nodes"].map { |variant| variant.slice("id", "sku").merge("inventoryItem" => variant["inventoryItem"].slice("id")) }
    { "productSet" => { "product" => created.slice("id", "title", "status").merge("variants" => page(variants)), "userErrors" => [] } }
  end

  def update_product(variables)
    found = products.fetch(variables.dig("product", "id"))
    input = variables["product"].except("id")
    input["descriptionHtml"] = @rewrite.call(input["descriptionHtml"]) if input.key?("descriptionHtml")
    # A text that changed keeps its translations, as outdated ones.
    translations[found["id"]].each { |locale, texts| outdated << [ found["id"], locale, "body_html" ] if texts.key?("body_html") } if input.key?("descriptionHtml") && input["descriptionHtml"] != found["descriptionHtml"]
    found.merge!(input)
    found["media"] = shop_media(found) + Array(variables["media"]).map { shop_image(next_id, status: @arriving[:status]) }
    found["mediaCount"] = { "count" => found["media"].size }
    # An active product is published where it was staged.
    found["resourcePublicationsV2"]["nodes"].each { |node| node["isPublished"] = @held_back.exclude?(node.dig("publication", "id")) } if found["status"] == "ACTIVE"
    { "productUpdate" => accepted("UpdateProduct", variables) }
  end

  def update_variants(variables)
    found = products.fetch(variables["productId"])
    variables["variants"].each do |input|
      variant = found["variants"]["nodes"].detect { |node| node["id"] == input["id"] }
      item = input["inventoryItem"].to_h
      variant["price"] = input["price"] if input.key?("price")
      variant["compareAtPrice"] = input["compareAtPrice"] if input.key?("compareAtPrice")
      variant["sku"] = item["sku"] if item.key?("sku")
      variant["inventoryItem"]["unitCost"] = { "amount" => item["cost"] } if item.key?("cost")
    end
    { "productVariantsBulkUpdate" => accepted("UpdateVariants", variables) }
  end

  # With a compareDigest the value must be the one it was read with, nil for
  # none: else nothing of the call is saved (Shopify's STALE_OBJECT).
  def set_metafields(variables)
    stale = variables["metafields"].each_with_index.filter_map do |field, index|
      next unless field.key?("compareDigest")

      held = products.fetch(field["ownerId"])["metafields"]["nodes"].detect { |node| node["key"] == field["key"] }
      { "field" => [ "metafields", index.to_s ], "message" => "The metafield has been modified since it was loaded.", "code" => "STALE_OBJECT" } unless (held && digest(held["value"])) == field["compareDigest"]
    end
    return { "metafieldsSet" => { "metafields" => [], "userErrors" => stale } } if stale.any?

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

    variables["translations"].each do |translation|
      value = translation["key"] == "body_html" ? @rewrite.call(translation["value"]) : translation["value"]
      translations[variables["resourceId"]][translation["locale"]][translation["key"]] = value
      outdated.delete([ variables["resourceId"], translation["locale"], translation["key"] ])
    end
    { "translationsRegister" => accepted("RegisterTranslations", variables) }
  end

  def publish(variables)
    product = products.fetch(variables["id"])
    nodes = product["resourcePublicationsV2"]["nodes"]
    # As the shop does it: a draft is staged for a channel, not published there.
    variables["input"].each { |entry| nodes << { "isPublished" => product["status"] == "ACTIVE", "publication" => { "id" => entry["publicationId"] } } }
    { "publishablePublish" => accepted("Publish", variables) }
  end

  # --- stock ---------------------------------------------------------------------

  # A sale in the shop: the available number of the variant with the SKU goes down.
  def sell(sku, units = 1)
    row = stock_row(sku)
    row["quantity"] -= units
    row["updatedAt"] = tick
  end

  # A sale that happens after the run read the stock and before its write arrives.
  def sell_before_write(sku, units = 1) = @sales_before_write << [ sku, units ]

  # The stock of a variant at a location, as a person set it in the shop.
  def stock!(sku, quantity, location: "gid://shopify/Location/11")
    variant = variant_with_sku(sku)
    variant["stock"] = Array(variant["stock"]).reject { |row| row["locationId"] == location } + [ { "locationId" => location, "name" => "available", "quantity" => quantity, "updatedAt" => tick } ]
  end

  def stock_of(sku) = stock_row(sku)&.dig("quantity")

  def stock_levels(variables)
    nodes = variables["ids"].map do |item|
      variant = variant_with_item(item) or next nil
      held = Array(variant["stock"]).detect { |row| row["locationId"] == variables["location"] }
      time = held && (held["updatedAt"] || STOCK_SINCE)
      { "id" => item, "inventoryLevel" => held && { "updatedAt" => time, "quantities" => [ { "name" => "available", "quantity" => held["quantity"], "updatedAt" => time } ] } }
    end
    { "nodes" => nodes }
  end

  # A compare-and-set, as the shop does it: refused when the number is not the one the caller read.
  def set_stock(variables)
    @sales_before_write.each { |sku, units| sell(sku, units) }
    @sales_before_write = []
    quantities = variables.dig("input", "quantities")
    stale = quantities.each_with_index.filter_map do |quantity, index|
      held = Array(variant_with_item(quantity["inventoryItemId"])&.dig("stock")).detect { |row| row["locationId"] == quantity["locationId"] }
      next if quantity["changeFromQuantity"] == (held ? held["quantity"] : 0)

      { "field" => [ "input", "quantities", index.to_s, "changeFromQuantity" ], "message" => "The quantity changed since it was read.", "code" => "CHANGE_FROM_QUANTITY_STALE" }
    end
    return { "inventorySetQuantities" => { "inventoryAdjustmentGroup" => nil, "userErrors" => stale } } if stale.any?

    quantities.each do |quantity|
      variant = variant_with_item(quantity["inventoryItemId"])
      held = Array(variant["stock"]).detect { |row| row["locationId"] == quantity["locationId"] }
      variant["stock"] = Array(variant["stock"]) + [ held = { "locationId" => quantity["locationId"], "name" => "available" } ] unless held
      held.merge!("quantity" => quantity["quantity"], "updatedAt" => tick)
    end
    { "inventorySetQuantities" => { "inventoryAdjustmentGroup" => { "id" => "gid://shopify/InventoryAdjustmentGroup/#{next_id}" }, "userErrors" => [] } }
  end

  # The warehouse location of a product, as a person set it in the shop: an
  # entry's ID, nil for none.
  def place!(id, value)
    nodes = products.fetch(id)["metafields"]["nodes"]
    nodes.reject! { |node| node["key"] == "warehouse_location" }
    nodes << { "key" => "warehouse_location", "type" => "metaobject_reference", "value" => value } if value
  end

  def place_of(id) = products.fetch(id)["metafields"]["nodes"].detect { |node| node["key"] == "warehouse_location" }&.dig("value")

  # Seal added the product to its group.
  def join_group(product_id, group) = products.fetch(product_id)["sellingPlanGroups"]["nodes"] << group

  private

  # One reading later: what the shop was processing may be done, or have failed.
  def process_images(found)
    waiting = shop_media(found).select { |image| image["status"] == @arriving[:status] }
    return unless @arriving[:become] && waiting.any?
    return unless (@arriving[:readings] -= 1) <= 0

    waiting.each do |image|
      image["status"] = @arriving[:become]
      image["mediaErrors"] = [ { "code" => "IMAGE_PROCESSING_FAILURE", "message" => "The image could not be processed." } ] if @arriving[:become] == "FAILED"
    end
  end

  # The category an ID of the input names, as the shop reads it back.
  def taxonomy_node(id) = id && (ShopifyHelpers::TAXONOMY_SEARCH.detect { |node| node["id"] == id } || { "id" => id, "fullName" => nil })

  def next_id = (@sequence += 1)
  def all_entries = ShopifyHelpers::REFERENCE_ENTRIES.flat_map { |type, found| found.map { |entry| entry.merge("type" => type) } } + entries
  def entries_of(type) = all_entries.select { |entry| entry["type"] == type }
  # Never earlier than now: whether a write arrived is told by the time of the number (ShopVariant#settle_stock_sent).
  def tick = (@clock = [ @clock + 60, Time.current.utc ].max).iso8601
  def variants = products.values.flat_map { |found| found["variants"]["nodes"] }
  def variant_with_sku(sku) = variants.detect { |variant| variant["sku"] == sku } || raise(ArgumentError, "no variant with the SKU #{sku}")
  def variant_with_item(item) = variants.detect { |variant| variant.dig("inventoryItem", "id") == item }
  def stock_row(sku) = Array(variant_with_sku(sku)["stock"]).first
  def digest(text) = Digest::SHA256.hexdigest(text.to_s)
  def option(id) = products.values.flat_map { |found| found["options"] }.detect { |entry| entry["id"] == id }
  def payload(name) = { "CreateEntry" => "metaobjectCreate", "CreateProduct" => "productSet", "UpdateProduct" => "productUpdate", "UpdateVariants" => "productVariantsBulkUpdate", "SetMetafields" => "metafieldsSet", "RegisterTranslations" => "translationsRegister", "Publish" => "publishablePublish", "SetStock" => "inventorySetQuantities" }.fetch(name)

  def accepted(name, variables)
    case name
    when "CreateProduct" then { "product" => { "id" => "gid://shopify/Product/#{next_id}", "title" => variables.dig("input", "title"), "status" => "DRAFT" }, "userErrors" => [] }
    when "CreateEntry" then { "metaobject" => { "id" => "gid://shopify/Metaobject/#{next_id}", "handle" => "new", "displayName" => variables.dig("metaobject", "fields", 0, "value") }, "userErrors" => [] }
    else { "userErrors" => [] }
    end
  end

  def variant_node(input)
    {
      "id" => "gid://shopify/ProductVariant/#{next_id}", "sku" => input["sku"], "price" => input["price"], "compareAtPrice" => nil, "inventoryPolicy" => input["inventoryPolicy"],
      "selectedOptions" => input["optionValues"].map { |value| { "name" => value["optionName"], "value" => value["name"] } },
      "inventoryItem" => { "id" => "gid://shopify/InventoryItem/#{next_id}", "tracked" => input.dig("inventoryItem", "tracked"), "unitCost" => { "amount" => input.dig("inventoryItem", "cost") } },
      "stock" => @stock_lost ? [] : input["inventoryQuantities"]
    }
  end
end
