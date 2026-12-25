module Shopify
  # Whether the shop already has what a plan would create: a variant with
  # one of the SKUs, drafts included, a product with the same title, or a
  # product whose studio and name agree with ours (Shopify::Likeness).
  # Queries only.
  #
  # The SKUs are searched for, which is exact. The title and the similar
  # products are looked for in code, in one complete reading of the shop's
  # products (Shopify::Catalogue), which one object makes once. Where the
  # shop could not be read completely, that is a Shopify::Error
  # (NotReadError) and never an empty answer (docs/SHOPIFY.md, "How the shop
  # is asked").
  #
  # That the list has a product at once after its creation is assumed, and
  # guarded where the import knows better: a product it created within the
  # last hour (RECENT) that the list lacks makes the reading incomplete.
  # Without that, the second of two new products for one statue would be
  # created. The prepared product's own link is no part of it: whether the
  # shop still has that one is asked by its ID.
  class ExistingProducts
    # How long a product the import created is looked for in the list. One
    # deleted in the shop meanwhile stands in the way for no longer.
    RECENT = 1.hour

    BY_SKU = <<~GRAPHQL.freeze
      query ExistingVariants($query: String!) {
        productVariants(first: 50, query: $query) { pageInfo { hasNextPage } nodes { id sku product { id title status } } }
      }
    GRAPHQL

    # A product of the shop that could be the one a plan describes, and why:
    # "sku" (a variant has one of the SKUs), "title" (the same title) or
    # "similar" (the studio and a name agree). `basis` is the strongest of
    # the reasons it was found for, `bases` all of them. `skus` are the
    # plan's SKUs the product has (`sku` is the first of them). `agreed` is
    # what agreed of a similar product (Likeness.call), nil for another and
    # for one recorded before #104.
    Match = Data.define(:product_id, :title, :status, :basis, :sku, :bases, :skus, :agreed) do
      def initialize(agreed: nil, **rest) = super

      # A match as a push recorded it (shop_pushes.matches).
      def self.recorded(row)
        new(
          product_id: row["product_id"], title: row["title"], status: row["status"], basis: row["basis"], sku: row["sku"],
          bases: Array(row["bases"]), skus: Array(row["skus"]), agreed: row["agreed"]
        )
      end

      # A whole title does not coincide by chance. A SKU can: it names
      # studio and character, and a studio makes more than one statue of a
      # character (owner, 2026-12-09). A name can as well.
      def titled? = bases.include?("title")
      def sku? = bases.include?("sku")
      # Whether the rule before #104 found it too: the vendor as written and
      # every word of the character in the title. That rule is all a row
      # recorded before knows.
      def whole? = agreed.nil? || agreed["whole"] != false
      # Similar, and only by what #104 added: it stops a creation, and
      # beside a link it is a note (ProductPlan#check_shop).
      def wider? = basis == "similar" && !whole?
    end

    BY_ID = <<~GRAPHQL.freeze
      query ExistingProduct($id: ID!) { product(id: $id) { id title status } }
    GRAPHQL

    # What #matches is asked for a prepared product: one place for it, so
    # that the plan and the links cannot ask differently. vendor: the studio
    # as the shop writes it, where it has it. The listings' studio and
    # character count beside ours: a model may have named the prepared
    # character, and the shop may have the supplier's name.
    def self.asked(prepared, skus:, vendor:)
      listings = prepared.supplier_products
      {
        skus: skus, title: prepared.title, studio: vendor.presence || prepared.studio, character: prepared.character,
        studios: [ prepared.studio, *listings.map(&:studio) ], names: listings.map { |listing| [ listing.character, "listing" ] },
        own: prepared.shop_product&.shopify_product_id
      }
    end

    def initialize(client: Client.new, catalogue: Catalogue.new(client: client))
      @client = client
      @catalogue = catalogue
    end

    # { "product_id", "title", "status" } of one product, or nil when the shop has none with this ID.
    def find(id)
      node = @client.query(BY_ID, { "id" => ShopProduct.gid(id) }).data["product"] or return nil

      { "product_id" => node["id"], "title" => node["title"], "status" => node["status"] }
    end

    # One row per product, with the strongest reason it was found for.
    # studios, names: what Likeness.call takes beside the plan's studio and
    # the prepared character. own: the product the prepared one is linked to.
    def matches(skus:, title:, studio:, character:, studios: [], names: [], own: nil)
      found = with_skus(skus).map { |row| [ row, "sku" ] } + with_title(title, own: own).map { |row| [ row, "title" ] } +
              alike(studio: studio, character: character, studios: studios, names: names, own: own).map { |row| [ row, "similar" ] }
      found.group_by { |row, _basis| row["product_id"] }.values.map do |rows|
        row, basis = rows.first
        skus = rows.filter_map { |found_row, _| found_row["sku"] }.uniq
        Match.new(
          product_id: row["product_id"], title: row["title"], status: row["status"], basis: basis, sku: row["sku"], bases: rows.map(&:last).uniq,
          skus: skus, agreed: rows.filter_map { |found_row, _| found_row["agreed"] }.first
        )
      end
    end

    # [ { "sku", "product_id", "title", "status" } ] for the SKUs the shop has.
    def with_skus(skus)
      skus = skus.filter_map { |sku| sku.to_s.strip.presence }.uniq
      return [] if skus.empty?

      found = @client.query(BY_SKU, { "query" => skus.map { |sku| "sku:#{quote(sku)}" }.join(" OR ") }).data["productVariants"]
      nodes, info = found.values_at("nodes", "pageInfo") if found.is_a?(Hash)
      more = info["hasNextPage"] if info.is_a?(Hash)
      skus_not_read("The shop's answer does not say completely which variants have these SKUs") unless nodes.is_a?(Array) && [ true, false ].include?(more)
      skus_not_read("The shop has more variants with these SKUs than one answer holds") if more

      # The search matches loosely; only the same SKU counts.
      nodes.select { |node| skus.any? { |sku| sku.casecmp?(node["sku"].to_s) } }.map do |node|
        { "sku" => node["sku"], "product_id" => node.dig("product", "id"), "title" => node.dig("product", "title"), "status" => node.dig("product", "status") }
      end
    end

    # The products of the shop with exactly this title, whatever its case.
    def with_title(title, own: nil)
      title = title.to_s.squish
      return [] if title.empty?

      products(own).select { |product| product.title.squish.casecmp?(title) }.map { |product| row(product) }
    end

    # The products of the shop whose studio and name agree with ours: what a
    # person would call "we have that one already", whatever its title is.
    # Without a studio or without a name nothing can agree, and nothing is
    # asked.
    def alike(studio:, character:, studios: [], names: [], own: nil)
      return [] if [ studio, *studios ].all?(&:blank?) || [ character, *names.map(&:first) ].none? { |name| Likeness.name?(name) }

      # The shop's products name a few studios many times: their keys are
      # worked out once, for this one comparison.
      keys = {}
      products(own).filter_map do |product|
        agreed = Likeness.call(product, studio: studio, character: character, studios: studios, names: names, keys: keys)
        row(product).merge("agreed" => agreed) if agreed
      end
    end

    private

    # The shop's products. What the import created is looked up before they
    # are read: a product created during the reading is not missed.
    def products(own)
      @recent ||= ShopProduct.where(origin: "created", created_at: RECENT.ago..).order(:id).pluck(:shopify_product_id)
      found = @catalogue.products
      @missing ||= @recent - found.map(&:id)
      missing = @missing - [ own ]
      return found if missing.empty?

      raise NotReadError, "The shop's products were not read completely: #{missing.join(', ')}, which the import created within the last hour, " \
                          "#{missing.one? ? 'is' : 'are'} not in the list. If #{missing.one? ? 'it was' : 'they were'} deleted in the shop, this ends an hour after the creation."
    end

    def skus_not_read(why) = raise(NotReadError.new("#{why}: they were not read.", code: "skus_not_read"))
    def row(product) = { "product_id" => product.id, "title" => product.title, "status" => product.status }
    def quote(text) = "\"#{text.to_s.gsub(/["\\]/) { |character| "\\#{character}" }}\""
  end
end
