module Shopify
  # The addresses of every picture of these products of the shop, as small
  # renditions the shop's API itself names (#165; docs/SHOPIFY.md, "The
  # pictures of the comparison"):
  #
  #   Shopify::Pictures.new(client: client).call(ids)
  #   # => { a product's ID => [ Picture, … ] }, in the order of the IDs
  #
  # Queries only, PRODUCTS products a request, each product's media to the
  # last page. A picture is an image of the product's media the shop has
  # finished processing; a film, a model and an image it could not process
  # have none. A product the shop no longer has is left out, and so is one
  # whose only pictures it is still processing: neither is a product without
  # a picture. A reading that
  # is not complete is an error (NotReadError), never a shorter list: a
  # picture it did not read would look like "another picture".
  class Pictures
    # position: the place among the product's pictures, from 1.
    Picture = Data.define(:media_id, :position, :url)

    FAILURES = [ RequestError, GraphqlError ].freeze
    # One query may cost 1,000 points, counted before it runs. Shopify's rule
    # (shopify.dev, "GraphQL Admin API rate limits"): an object 1, a scalar 0,
    # a connection by its "first", without a formula for it. Counted at the
    # most, every object that could come back, a product costs 2 and each of
    # its media 2: 20 products of 20 media come to 840, and 50 of 50 would be
    # 5,100. Tried on 2026-12-28 with 8 products of 40 media: 18 points, so
    # Shopify counts far less. Where it says a query is too large all the
    # same, half as many products are asked for (TOO_LARGE).
    PRODUCTS = 20
    MEDIA = 20
    TOO_LARGE = "MAX_COST_EXCEEDED".freeze
    MEDIA_PAGE = 100
    # A stop for a product whose media do not end.
    MAX_PAGES = 20
    # The longer side of a rendition is at most this.
    SIDE = 512
    NODES = "nodes { id mediaContentType status ... on MediaImage { image { url(transform: { maxWidth: #{SIDE}, maxHeight: #{SIDE} }) } } } pageInfo { hasNextPage endCursor }".freeze
    QUERY = <<~GRAPHQL.freeze
      query ShopPictures($ids: [ID!]!) {
        nodes(ids: $ids) { ... on Product { id media(first: #{MEDIA}) { #{NODES} } } }
      }
    GRAPHQL
    MORE = <<~GRAPHQL.freeze
      query ShopPicturesOfProduct($id: ID!, $after: String) {
        product(id: $id) { id media(first: #{MEDIA_PAGE}, after: $after) { #{NODES} } }
      }
    GRAPHQL

    def initialize(client: Client.new)
      @client = client
    end

    # Raises NotReadError, or another Shopify::Error where the shop refuses to be asked at all.
    def call(ids)
      size = PRODUCTS
      left = ids.dup
      found = {}
      while left.any?
        slice = left.first(size)
        begin
          nodes = @client.query(QUERY, { "ids" => slice }).data["nodes"]
        rescue GraphqlError => e
          raise unless e.codes.include?(TOO_LARGE) && slice.size > 1

          size = slice.size / 2
          next
        end
        found.merge!(products(slice, nodes))
        left = left.drop(slice.size)
      end
      found
    rescue *FAILURES => e
      incomplete(e.message)
    end

    private

    def products(slice, nodes)
      incomplete("an answer does not have every product that was asked for.") unless nodes.is_a?(Array) && nodes.size == slice.size

      slice.zip(nodes).each_with_object({}) do |(id, node), found|
        # The shop has no such product any more.
        next if node.nil?

        incomplete("an answer is of another product than the one asked for.") unless node.is_a?(Hash) && node["id"] == id
        all = media(id, node)
        pictures = all.filter_map { |one| picture(one) }.uniq(&:first).map.with_index(1) { |(media_id, url), position| Picture.new(media_id: media_id, position: position, url: url) }
        found[id] = pictures unless pictures.empty? && all.any? { |one| coming?(one) }
      end
    end

    # Every media of a product, to the last page.
    def media(id, product)
      media, more, cursor = page(product)
      pages = 0
      while more
        incomplete("the pictures of a product did not end after #{MAX_PAGES} pages.") if (pages += 1) > MAX_PAGES

        product = @client.query(MORE, { "id" => id, "after" => cursor }).data["product"]
        incomplete("a product was gone before all of its pictures were read.") unless product.is_a?(Hash) && product["id"] == id
        nodes, more, cursor = page(product)
        media += nodes
      end
      media
    end

    # [ the media, whether there are more, where they start ]
    def page(product)
      list = product["media"]
      nodes = list["nodes"] if list.is_a?(Hash)
      incomplete("an answer has no list of pictures.") unless nodes.is_a?(Array)
      info = list["pageInfo"]
      incomplete("an answer does not say whether a product has more pictures.") unless info.is_a?(Hash) && [ true, false ].include?(info["hasNextPage"])
      incomplete("an answer does not say where a product's next pictures start.") if info["hasNextPage"] && info["endCursor"].blank?

      [ nodes, info["hasNextPage"], info["endCursor"] ]
    end

    # [ the ID, the address ], or nil for what is no picture.
    def picture(node)
      incomplete("a picture has no ID or does not say what it is.") unless node.is_a?(Hash) && node["id"].present? && node["mediaContentType"].present?
      return if node["mediaContentType"] != "IMAGE"

      url = node.dig("image", "url")
      return [ node["id"], url ] if url.present?

      incomplete("a picture has no address.") if node["status"] == "READY"
    end

    # A picture the shop has not finished processing: it has no address yet.
    def coming?(node) = node["mediaContentType"] == "IMAGE" && %w[UPLOADED PROCESSING].include?(node["status"])

    def incomplete(why) = raise(NotReadError, "The addresses of the shop's pictures were not read completely: #{why}")
  end
end
