module Shopify
  # A product of the shop as it is now: what a completion compares a plan
  # with. Queries only.
  #
  #   state = Shopify::ProductState.read("gid://shopify/Product/1", locales: %w[de fr])
  #   state.nil?   # the shop has no such product (any more)
  #
  # A reading is complete or it is an error. A list that did not fit into one
  # answer would make something the product has look missing, and what looks
  # missing is what a completion adds.
  #
  # publications are the sales channels the product is selected for, whether
  # it is published there now or not. A draft is published nowhere: Shopify
  # lists its channels as staged (isPublished false) until it is activated.
  # Asking for isPublished made every channel of a new draft look missing
  # (first write, 2026-12-08). published are the channels that show it now.
  #
  # media is every image with the status the shop gives it: an image the
  # shop accepted is processed afterwards, and may fail then.
  #
  # The stock is read only when asked for (stock_at: a location): a variant
  # then has "available", the quantity at that location, or nil where the
  # shop keeps none there. It is compared once, right after a product was
  # created; later it is the shop's.
  #
  # category is Shopify's standard product category, { "id", "fullName" },
  # or nil where the product has none. An answer without the field is an
  # error: a category that was not read would look missing.
  #
  # A variant's compareAtPrice is the price the shop shows crossed out, nil
  # where it has none. An answer without the field is an error too: a
  # compare-at price that was not read would look absent, and absent is
  # what lets a discount start (Discounts::Policy).
  class ProductState
    State = Data.define(
      :id, :title, :handle, :status, :vendor, :product_type, :category, :tags, :template, :description_html, :media_count, :media,
      :options, :variants, :metafields, :publications, :published, :selling_plan_groups, :translations
    ) do
      def default_variant_only? = variants.size == 1 && variants.first["options"].keys == [ DEFAULT_OPTION ]
      def draft? = status == DRAFT
      def active? = status == ACTIVE
      # Images the shop has not finished with, and those it gave up on.
      def media_waiting = media.select { |image| WAITING.include?(image["status"]) }
      def media_failed = media.select { |image| image["status"] == FAILED }
      def as_json(*) = to_h.as_json
    end

    DRAFT = "DRAFT".freeze
    ACTIVE = "ACTIVE".freeze
    # The statuses of an image (MediaStatus): on its way, or given up on.
    WAITING = %w[UPLOADED PROCESSING].freeze
    FAILED = "FAILED".freeze
    # What Shopify calls the one option of a product without options.
    DEFAULT_OPTION = "Title".freeze
    DEFAULT_VALUE = "Default Title".freeze
    VARIANTS = 100
    PRODUCT = <<~GRAPHQL.freeze
      query ProductState($id: ID!, $namespace: String!) {
        product(id: $id) {
          id title handle descriptionHtml status vendor productType tags templateSuffix
          category { id fullName }
          options { id name }
          variants(first: #{VARIANTS}) {
            nodes { id sku price compareAtPrice inventoryPolicy selectedOptions { name value } inventoryItem { id tracked unitCost { amount } } }
            pageInfo { hasNextPage }
          }
          metafields(first: 50, namespace: $namespace) { nodes { key type value compareDigest } pageInfo { hasNextPage } }
          sellingPlanGroups(first: 20) { nodes { id name } pageInfo { hasNextPage } }
          resourcePublicationsV2(first: 50, onlyPublished: false) { nodes { publication { id } } pageInfo { hasNextPage } }
          published: resourcePublicationsV2(first: 50, onlyPublished: true) { nodes { publication { id } } pageInfo { hasNextPage } }
        }
      }
    GRAPHQL
    # A query of its own: with the variants it would cost more than one
    # query may.
    MEDIA_PAGE = 100
    MEDIA = <<~GRAPHQL.freeze
      query ProductStateMedia($id: ID!, $after: String) {
        product(id: $id) {
          media(first: #{MEDIA_PAGE}, after: $after) {
            nodes { id status mediaContentType mediaErrors { code message } }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    GRAPHQL
    STOCK = <<~GRAPHQL.freeze
      query ProductStateStock($id: ID!, $location: ID!) {
        product(id: $id) {
          variants(first: #{VARIANTS}) {
            nodes { id inventoryItem { inventoryLevel(locationId: $location) { quantities(names: ["available"]) { name quantity } } } }
            pageInfo { hasNextPage }
          }
        }
      }
    GRAPHQL
    TRANSLATIONS = <<~GRAPHQL.freeze
      query ProductStateTranslations($id: ID!, $locale: String!) {
        product(id: $id) { translations(locale: $locale) { key value } options { name translations(locale: $locale) { key value } } }
      }
    GRAPHQL
    EXISTS = <<~GRAPHQL.freeze
      query LinkedProduct($id: ID!) {
        product(id: $id) { id }
      }
    GRAPHQL
    LISTS = %w[variants metafields sellingPlanGroups resourcePublicationsV2 published].freeze

    def self.read(id, locales: [], client: Client.new, namespace: References::NAMESPACE, stock_at: nil)
      new(client, namespace).read(ShopProduct.gid(id), locales, stock_at)
    end

    # Whether the shop has the product, and nothing else of it. An answer
    # that does not say so is an error, never a no.
    def self.exists?(id, client: Client.new)
      data = client.query(EXISTS, { "id" => ShopProduct.gid(id) }).data
      raise Error, "The shop's answer does not say whether it has the product #{id}." unless data.is_a?(Hash) && data.key?("product")

      !data["product"].nil?
    end

    # The images alone, as they are now: what a push waits for after it sent some.
    def self.media(id, client: Client.new) = new(client, References::NAMESPACE).media(ShopProduct.gid(id))

    def initialize(client, namespace)
      @client = client
      @namespace = namespace
    end

    def read(id, locales, stock_at = nil)
      product = @client.query(PRODUCT, { "id" => id, "namespace" => @namespace }).data["product"] or return nil
      LISTS.each do |list|
        raise Error, "The product #{id} has more #{list} than one answer holds: its state was not read." if product.dig(list, "pageInfo", "hasNextPage")
      end
      raise Error, "The shop's answer for the product #{id} has no category field: its state was not read." unless product.key?("category")
      if product.dig("variants", "nodes").any? { |node| !node.key?("compareAtPrice") }
        raise Error, "The shop's answer for the product #{id} has a variant without a compareAtPrice field: its state was not read."
      end

      stock = stock_at ? stock(id, stock_at) : nil
      images = media(id)

      State.new(
        id: product["id"], title: product["title"], handle: product["handle"], status: product["status"], vendor: product["vendor"].presence,
        product_type: product["productType"].presence, category: product["category"]&.slice("id", "fullName"), tags: Array(product["tags"]),
        template: product["templateSuffix"].presence,
        description_html: product["descriptionHtml"].presence, media_count: images.size, media: images,
        options: product["options"].map { |option| option.slice("id", "name") },
        variants: product.dig("variants", "nodes").map { |node| variant(node, stock) },
        metafields: product.dig("metafields", "nodes").to_h { |field| [ field["key"], field.slice("type", "value", "compareDigest") ] },
        publications: product.dig("resourcePublicationsV2", "nodes").map { |node| node.dig("publication", "id") },
        published: product.dig("published", "nodes").map { |node| node.dig("publication", "id") },
        selling_plan_groups: product.dig("sellingPlanGroups", "nodes").map { |node| node.slice("id", "name") },
        translations: locales.to_h { |locale| [ locale, translations(id, locale) ] }
      )
    end

    # Every image, page by page: [{ "id", "status", "type", "errors" }].
    def media(id)
      images = []
      after = nil
      loop do
        page = @client.query(MEDIA, { "id" => id, "after" => after }).data.dig("product", "media") or return images
        images.concat(page["nodes"].map { |node| image(node) })
        return images unless page.dig("pageInfo", "hasNextPage")

        after = page.dig("pageInfo", "endCursor") or raise Error, "The images of #{id} did not fit into one answer and the shop named no next page: its state was not read."
      end
    end

    private

    def variant(node, stock)
      {
        "id" => node["id"], "sku" => node["sku"].presence, "price" => node["price"], "compareAtPrice" => node["compareAtPrice"], "cost" => node.dig("inventoryItem", "unitCost", "amount"),
        "tracked" => node.dig("inventoryItem", "tracked"), "inventoryPolicy" => node["inventoryPolicy"],
        "inventory_item_id" => node.dig("inventoryItem", "id"), "options" => node["selectedOptions"].to_h { |option| option.values_at("name", "value") }
      }.merge(stock ? { "available" => stock[node["id"]] } : {})
    end

    def image(node)
      {
        "id" => node["id"], "status" => node["status"], "type" => node["mediaContentType"],
        "errors" => Array(node["mediaErrors"]).map { |error| [ error["code"], error["message"] ].compact.join(": ") }
      }
    end

    # { variant ID => what is available at the location, or nil where the shop keeps no stock of it there }
    def stock(id, location)
      variants = @client.query(STOCK, { "id" => id, "location" => location }).data.dig("product", "variants") or return {}
      raise Error, "The product #{id} has more variants than one answer holds: its stock was not read." if variants.dig("pageInfo", "hasNextPage")

      variants["nodes"].to_h do |node|
        quantities = node.dig("inventoryItem", "inventoryLevel", "quantities")
        [ node["id"], Array(quantities).detect { |quantity| quantity["name"] == "available" }&.dig("quantity") ]
      end
    end

    # { "title" => "…", "body_html" => "…", "options" => { "Scale" => "Maßstab" } }
    def translations(id, locale)
      product = @client.query(TRANSLATIONS, { "id" => id, "locale" => locale }).data["product"] or return {}
      texts = product["translations"].to_h { |entry| [ entry["key"], entry["value"].presence ] }.compact
      names = product["options"].to_h { |option| [ option["name"], option["translations"].find { |entry| entry["key"] == "name" }&.dig("value").presence ] }.compact
      texts.merge("options" => names)
    end
  end
end
