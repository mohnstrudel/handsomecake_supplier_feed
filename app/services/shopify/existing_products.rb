module Shopify
  # Whether the shop already has what a plan would create: a variant with
  # one of the SKUs, drafts included, a product with the same title, or a
  # product of the same studio that names the same character. Queries only.
  class ExistingProducts
    BY_SKU = <<~GRAPHQL.freeze
      query ExistingVariants($query: String!) {
        productVariants(first: 50, query: $query) { nodes { id sku product { id title status } } }
      }
    GRAPHQL
    BY_TITLE = <<~GRAPHQL.freeze
      query ExistingProducts($query: String!) {
        products(first: 10, query: $query) { nodes { id title status } }
      }
    GRAPHQL

    # A product of the shop that could be the one a plan describes, and why:
    # "sku" (a variant has one of the SKUs), "title" (the same title) or
    # "similar" (the same studio names the same character). `basis` is the
    # strongest of the reasons it was found for, `bases` all of them. `skus`
    # are the plan's SKUs the product has (`sku` is the first of them).
    Match = Data.define(:product_id, :title, :status, :basis, :sku, :bases, :skus) do
      # A match as a push recorded it (shop_pushes.matches).
      def self.recorded(row)
        new(
          product_id: row["product_id"], title: row["title"], status: row["status"], basis: row["basis"], sku: row["sku"],
          bases: Array(row["bases"]), skus: Array(row["skus"])
        )
      end

      # A whole title does not coincide by chance. A SKU can: it names
      # studio and character, and a studio makes more than one statue of a
      # character (owner, 2026-12-09). A name can as well.
      def titled? = bases.include?("title")
      def sku? = bases.include?("sku")
    end

    BY_ID = <<~GRAPHQL.freeze
      query ExistingProduct($id: ID!) { product(id: $id) { id title status } }
    GRAPHQL

    def initialize(client: Client.new)
      @client = client
    end

    # { "product_id", "title", "status" } of one product, or nil when the shop has none with this ID.
    def find(id)
      node = @client.query(BY_ID, { "id" => ShopProduct.gid(id) }).data["product"] or return nil

      { "product_id" => node["id"], "title" => node["title"], "status" => node["status"] }
    end

    # One row per product, with the strongest reason it was found for.
    def matches(skus:, title:, studio:, character:)
      found = with_skus(skus).map { |row| [ row, "sku" ] } + with_title(title).map { |row| [ row, "title" ] } +
              of_studio_with(studio: studio, character: character).map { |row| [ row, "similar" ] }
      found.group_by { |row, _basis| row["product_id"] }.values.map do |rows|
        row, basis = rows.first
        skus = rows.filter_map { |found_row, _| found_row["sku"] }.uniq
        Match.new(product_id: row["product_id"], title: row["title"], status: row["status"], basis: basis, sku: row["sku"], bases: rows.map(&:last).uniq, skus: skus)
      end
    end

    # [ { "sku", "product_id", "title", "status" } ] for the SKUs the shop has.
    def with_skus(skus)
      skus = skus.filter_map { |sku| sku.to_s.strip.presence }.uniq
      return [] if skus.empty?

      nodes = @client.query(BY_SKU, { "query" => skus.map { |sku| "sku:#{quote(sku)}" }.join(" OR ") }).data.dig("productVariants", "nodes")
      # The search matches loosely; only the same SKU counts.
      Array(nodes).select { |node| skus.any? { |sku| sku.casecmp?(node["sku"].to_s) } }.map do |node|
        { "sku" => node["sku"], "product_id" => node.dig("product", "id"), "title" => node.dig("product", "title"), "status" => node.dig("product", "status") }
      end
    end

    def with_title(title)
      title = title.to_s.squish
      return [] if title.empty?

      nodes = @client.query(BY_TITLE, { "query" => "title:#{quote(title)}" }).data.dig("products", "nodes")
      Array(nodes).select { |node| node["title"].to_s.squish.casecmp?(title) }.map do |node|
        { "product_id" => node["id"], "title" => node["title"], "status" => node["status"] }
      end
    end

    # Products of the same studio that name the same character: what a
    # person would call "we have that one already", whatever its title is.
    def of_studio_with(studio:, character:)
      words = Imports::Names.slug(character).split("-").reject { |word| word.size < 2 }
      return [] if studio.blank? || words.empty?

      nodes = @client.query(BY_TITLE.sub("first: 10", "first: 50"), { "query" => "vendor:#{quote(studio.to_s.squish)} AND #{quote(words.max_by(&:size))}" }).data.dig("products", "nodes")
      Array(nodes).select { |node| (words - Imports::Names.slug(node["title"]).split("-")).empty? }.map do |node|
        { "product_id" => node["id"], "title" => node["title"], "status" => node["status"] }
      end
    end

    private

    def quote(text) = "\"#{text.to_s.gsub(/["\\]/) { |character| "\\#{character}" }}\""
  end
end
