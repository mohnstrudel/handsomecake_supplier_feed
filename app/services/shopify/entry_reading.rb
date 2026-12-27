module Shopify
  # Every entry of one type as the shop has it now, read to the last page
  # with the caller's client, by queries: what the creation of an entry
  # rests on (Franchises::ShopEntry, #115; Shopify::StudioCheck, #159). The
  # stored references do not stand in for it: a person may have created the
  # entry a minute ago.
  #
  #   Shopify::EntryReading.call(client: client, type: "franchise")   # => [ { "id", "handle", "name" }, … ]
  #
  # A list that does not end is no reading (Incomplete): half a list would
  # create a second entry. An error of the client goes through as it is.
  module EntryReading
    PAGE = 250
    PAGE_LIMIT = 40

    # message: what became of the list, to follow "The shop's list of …".
    class Incomplete < StandardError; end

    module_function

    def call(client:, type:)
      found = []
      cursor = nil
      PAGE_LIMIT.times do
        connection = client.query(Mutations::ENTRIES, { "type" => type, "first" => PAGE, "after" => cursor }).data["metaobjects"].to_h
        page = connection["pageInfo"] or raise Incomplete, "came without its end"
        found.concat(Array(connection["nodes"]).map { |node| { "id" => node["id"].to_s, "handle" => node["handle"], "name" => node["displayName"].presence || node["handle"].to_s } })
        return found unless page["hasNextPage"]

        cursor = page["endCursor"]
      end
      raise Incomplete, "did not end after #{PAGE_LIMIT} pages"
    end
  end
end
