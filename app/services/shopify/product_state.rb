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
  # (first write, 2026-12-08).
  class ProductState
    State = Data.define(
      :id, :title, :handle, :status, :vendor, :product_type, :tags, :template, :description_html, :media_count,
      :options, :variants, :metafields, :publications, :selling_plan_groups, :translations
    ) do
      def default_variant_only? = variants.size == 1 && variants.first["options"].keys == [ DEFAULT_OPTION ]
      def as_json(*) = to_h.as_json
    end

    # What Shopify calls the one option of a product without options.
    DEFAULT_OPTION = "Title".freeze
    DEFAULT_VALUE = "Default Title".freeze
    VARIANTS = 100
    PRODUCT = <<~GRAPHQL.freeze
      query ProductState($id: ID!, $namespace: String!) {
        product(id: $id) {
          id title handle descriptionHtml status vendor productType tags templateSuffix
          mediaCount { count }
          options { id name }
          variants(first: #{VARIANTS}) {
            nodes { id sku price inventoryPolicy selectedOptions { name value } inventoryItem { id tracked unitCost { amount } } }
            pageInfo { hasNextPage }
          }
          metafields(first: 50, namespace: $namespace) { nodes { key type value } pageInfo { hasNextPage } }
          sellingPlanGroups(first: 20) { nodes { id name } pageInfo { hasNextPage } }
          resourcePublicationsV2(first: 50, onlyPublished: false) { nodes { publication { id } } pageInfo { hasNextPage } }
        }
      }
    GRAPHQL
    TRANSLATIONS = <<~GRAPHQL.freeze
      query ProductStateTranslations($id: ID!, $locale: String!) {
        product(id: $id) { translations(locale: $locale) { key value } options { name translations(locale: $locale) { key value } } }
      }
    GRAPHQL
    LISTS = %w[variants metafields sellingPlanGroups resourcePublicationsV2].freeze

    def self.read(id, locales: [], client: Client.new, namespace: References::NAMESPACE)
      new(client, namespace).read(ShopProduct.gid(id), locales)
    end

    def initialize(client, namespace)
      @client = client
      @namespace = namespace
    end

    def read(id, locales)
      product = @client.query(PRODUCT, { "id" => id, "namespace" => @namespace }).data["product"] or return nil
      LISTS.each do |list|
        raise Error, "The product #{id} has more #{list} than one answer holds: its state was not read." if product.dig(list, "pageInfo", "hasNextPage")
      end

      State.new(
        id: product["id"], title: product["title"], handle: product["handle"], status: product["status"], vendor: product["vendor"].presence,
        product_type: product["productType"].presence, tags: Array(product["tags"]), template: product["templateSuffix"].presence,
        description_html: product["descriptionHtml"].presence, media_count: product.dig("mediaCount", "count").to_i,
        options: product["options"].map { |option| option.slice("id", "name") },
        variants: product.dig("variants", "nodes").map { |node| variant(node) },
        metafields: product.dig("metafields", "nodes").to_h { |field| [ field["key"], field.slice("type", "value") ] },
        publications: product.dig("resourcePublicationsV2", "nodes").map { |node| node.dig("publication", "id") },
        selling_plan_groups: product.dig("sellingPlanGroups", "nodes").map { |node| node.slice("id", "name") },
        translations: locales.to_h { |locale| [ locale, translations(id, locale) ] }
      )
    end

    private

    def variant(node)
      {
        "id" => node["id"], "sku" => node["sku"].presence, "price" => node["price"], "cost" => node.dig("inventoryItem", "unitCost", "amount"),
        "tracked" => node.dig("inventoryItem", "tracked"), "inventoryPolicy" => node["inventoryPolicy"],
        "inventory_item_id" => node.dig("inventoryItem", "id"), "options" => node["selectedOptions"].to_h { |option| option.values_at("name", "value") }
      }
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
