module Shopify
  # Every product of the shop, as far as recognising one takes: its ID,
  # title, vendor and status. Drafts and unlisted products are in it: no
  # status is left out.
  #
  #   catalogue = Shopify::Catalogue.new(client: client)
  #   catalogue.products   # => [ Product, … ], read on the first call
  #
  # The products are read to the last page, without a search: a search lags
  # behind a write, matches loosely and answers with a first few. A reading
  # that is not complete is an error, never a shorter list: what it did not
  # read would look like "the shop has none", and a second product would be
  # created. One object holds one reading and it is kept nowhere else: who
  # writes reads the shop itself (docs/SHOPIFY.md, "How the shop is asked").
  # Queries only.
  class Catalogue
    Product = Data.define(:id, :title, :vendor, :status)

    # What a push records of a reading that was not complete.
    STEP = "shop_products".freeze
    OPERATION = "ShopCatalogue".freeze
    # What can fail about this reading alone, while the shop answers other
    # requests: such a request makes the reading incomplete. Refused
    # credentials and a throttle the client could not wait out do not: they
    # hold for every request.
    FAILURES = [ RequestError, GraphqlError ].freeze

    # The most products one request may answer with.
    PAGE = 250
    # A stop for a reading that does not end: 50,000 products.
    MAX_PAGES = 200
    QUERY = <<~GRAPHQL.freeze
      query ShopCatalogue($after: String) {
        productsCount(limit: null) { count precision }
        products(first: #{PAGE}, after: $after, sortKey: ID) {
          pageInfo { hasNextPage endCursor }
          nodes { id title vendor status }
        }
      }
    GRAPHQL

    def initialize(client: Client.new)
      @client = client
    end

    # Raises NotReadError where the products were not read completely, and
    # another Shopify::Error where the shop refuses to be asked at all; the
    # next call then reads again.
    def products = @products ||= read.freeze

    private

    def read
      found = {}
      cursor = nil
      MAX_PAGES.times do
        data = @client.query(QUERY, { "after" => cursor }).data
        nodes, more, cursor = page(data)
        nodes.each { |node| product(node).then { |row| found[row.id] = row } }
        next if more

        check_count(data["productsCount"], found.size)
        return found.values
      end
      incomplete("the list did not end after #{MAX_PAGES} pages.")
    rescue *FAILURES => e
      incomplete(e.message)
    end

    # [ the nodes, whether there are more, where they start ]
    def page(data)
      list = data["products"] if data.is_a?(Hash)
      nodes = list["nodes"] if list.is_a?(Hash)
      incomplete("an answer has no list of products.") unless nodes.is_a?(Array)
      info = list["pageInfo"]
      incomplete("an answer does not say whether there are more.") unless info.is_a?(Hash) && [ true, false ].include?(info["hasNextPage"])
      incomplete("an answer does not say where the next page starts.") if info["hasNextPage"] && info["endCursor"].blank?

      [ nodes, info["hasNextPage"], info["endCursor"] ]
    end

    def product(node)
      node = {} unless node.is_a?(Hash)
      incomplete("a product has no ID, title, vendor or status.") unless node["id"].to_s.match?(ShopProduct::ID) && node["title"].present? && node["status"].present? && node["vendor"]

      Product.new(id: node["id"], title: node["title"], vendor: node["vendor"], status: node["status"])
    end

    # The shop's own count, as of the last page. More products than it
    # counts is fine: one was deleted while the shop was read.
    def check_count(counted, read)
      count, precision = counted.values_at("count", "precision") if counted.is_a?(Hash)
      incomplete("the shop did not count them exactly.") unless precision == "EXACT" && count.is_a?(Integer)
      incomplete("the shop counts #{count}, and #{read} were read.") if count > read
    end

    def incomplete(why) = raise(NotReadError, "The shop's products were not read completely: #{why}")
  end
end
