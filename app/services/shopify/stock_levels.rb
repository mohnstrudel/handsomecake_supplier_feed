module Shopify
  # What the shop has available of inventory items at one location, with
  # the time the shop gives for each number. Queries only.
  #
  #   Shopify::StockLevels.read(%w[gid://shopify/InventoryItem/1], location: "gid://shopify/Location/11")
  #   # => { "gid://shopify/InventoryItem/1" => #<data Level available=2, updated_at=…> }
  #
  # An item the shop does not stock at the location has the level nil; an
  # item the shop does not know is missing from the answer. A reading is
  # complete or it is an error, as everywhere: an answer that leaves an item
  # out without saying why raises.
  module StockLevels
    Level = Data.define(:available, :updated_at)

    BATCH = 50
    QUERY = <<~GRAPHQL.freeze
      query StockLevels($ids: [ID!]!, $location: ID!) {
        nodes(ids: $ids) {
          ... on InventoryItem {
            id
            inventoryLevel(locationId: $location) { updatedAt quantities(names: ["available"]) { name quantity updatedAt } }
          }
        }
      }
    GRAPHQL

    module_function

    # { item ID => Level, or nil where the shop keeps no stock of it there }
    def read(items, location:, client: Client.new, now: Time.current)
      items.uniq.each_slice(BATCH).each_with_object({}) do |batch, levels|
        nodes = client.query(QUERY, { "ids" => batch, "location" => location }).data["nodes"]
        raise Error, "The shop answered #{Array(nodes).size} items for #{batch.size}: the stock was not read." unless nodes.is_a?(Array) && nodes.size == batch.size

        batch.zip(nodes).each do |item, node|
          next if node.nil?
          raise Error, "The shop answered #{node['id']} for #{item}: the stock was not read." unless node["id"] == item

          levels[item] = level(node["inventoryLevel"], now)
        end
      end
    end

    def level(found, now)
      return nil if found.nil?

      quantity = Array(found["quantities"]).detect { |entry| entry["name"] == "available" } or return nil
      at = quantity["updatedAt"].presence || found["updatedAt"].presence
      Level.new(available: quantity["quantity"], updated_at: at ? Time.iso8601(at) : now)
    end
  end
end
