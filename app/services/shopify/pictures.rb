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
  # have none. A product the shop no longer has is left out. A reading that
  # is not complete is an error (NotReadError), never a shorter list: a
  # picture it did not read would look like "another picture".
  class Pictures
    # position: the place among the product's pictures, from 1.
    Picture = Data.define(:media_id, :position, :url)

    FAILURES = [ RequestError, GraphqlError ].freeze
    # Tried against the live shop on 2026-12-28 with 8 products of 40 media
    # each: 18 points of the 1,000 one query may cost.
    PRODUCTS = 50
    MEDIA = 50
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
      ids.each_slice(PRODUCTS).each_with_object({}) do |slice, found|
        nodes = @client.query(QUERY, { "ids" => slice }).data["nodes"]
        incomplete("an answer does not have every product that was asked for.") unless nodes.is_a?(Array) && nodes.size == slice.size

        slice.zip(nodes) do |id, node|
          # The shop has no such product any more.
          next if node.nil?

          incomplete("an answer is of another product than the one asked for.") unless node.is_a?(Hash) && node["id"] == id
          found[id] = pictures(id, node)
        end
      end
    rescue *FAILURES => e
      incomplete(e.message)
    end

    private

    def pictures(id, product)
      media, more, cursor = page(product)
      pages = 0
      while more
        incomplete("the pictures of a product did not end after #{MAX_PAGES} pages.") if (pages += 1) > MAX_PAGES

        product = @client.query(MORE, { "id" => id, "after" => cursor }).data["product"]
        incomplete("a product was gone before all of its pictures were read.") unless product.is_a?(Hash) && product["id"] == id
        nodes, more, cursor = page(product)
        media += nodes
      end
      media.filter_map { |node| picture(node) }.uniq(&:first).map.with_index(1) { |(media_id, url), position| Picture.new(media_id: media_id, position: position, url: url) }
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

    def incomplete(why) = raise(NotReadError, "The addresses of the shop's pictures were not read completely: #{why}")
  end
end
