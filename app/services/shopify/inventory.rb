module Shopify
  # Every variant of the shop with its product and its numbers at the stock
  # location (#51; docs/SHOPIFY.md, "The shop's inventory"): what the page
  # "Shop inventory" shows of a reading a person started.
  #
  #   found = Shopify::Inventory.new(client: client).call
  #   found.location_name   # => "Main Warehouse"
  #   found.variants        # => [ Variant, … ]
  #
  # The variants are read to the last page, without a search, drafts and
  # archived products included, and checked against the shop's own counts
  # of its products and its variants. A reading that is not complete is an
  # error, never a shorter list: what it did not read would look like "the
  # shop has no such variant", and a variant that sells without stock would
  # go unseen. The location is the one the stored reading of the shop's
  # references names for the stock, asked of the shop again here: a location
  # the shop no longer has, or no longer uses, is an error too, since every
  # variant would look like "not stocked there".
  #
  # Queries only, with the scopes the app has (read_products,
  # read_inventory, read_locations). The numbers are counts: no order and
  # nothing of a customer is asked for. This object stores nothing
  # (ShopInventoryReading#complete! does).
  class Inventory
    # One variant with its product. policy: "DENY" or "CONTINUE" (sells when
    # out of stock). tracked: whether the shop counts its stock. stocked:
    # whether the shop keeps it at the location; without, the three numbers
    # are nil.
    Variant = Data.define(:product_id, :handle, :title, :vendor, :status, :variant_id, :position, :sku, :options, :policy, :tracked,
                          :inventory_item_id, :stocked, :available, :on_hand, :committed)
    Reading = Data.define(:location_id, :location_name, :variants)

    OPERATION = "ShopInventory".freeze
    # What can fail about this reading alone: such a request makes it
    # incomplete. Refused credentials and a throttle the client could not
    # wait out hold for every request, and are raised as they are.
    FAILURES = [ RequestError, GraphqlError ].freeze
    # The numbers asked for of a level, by the shop's names.
    QUANTITIES = %w[available on_hand committed].freeze
    # The two answers of the shop to "sell when out of stock?".
    POLICIES = %w[DENY CONTINUE].freeze

    # A variant asks for six objects (itself, its options, its product, its
    # inventory item, the level and its numbers): 50 a page stay well under
    # the 1,000 points one query may cost. Tried against the live shop on
    # 2026-12-23: a page cost less than a tenth of that, both counts were
    # exact and agreed with what the list gave.
    PAGE = 50
    # What a person does where the stored location does not carry.
    ENTRIES = %(Read the shop's entries again, with the button of that name on a product's page (tab "Prepared data", at the variants).).freeze
    # A stop for a reading that does not end: 50,000 variants.
    MAX_PAGES = 1_000
    QUERY = <<~GRAPHQL.freeze
      query ShopInventory($after: String, $location: ID!) {
        location(id: $location) { id name isActive }
        productsCount(limit: null) { count precision }
        productVariantsCount(limit: null) { count precision }
        productVariants(first: #{PAGE}, after: $after, sortKey: ID) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id sku position inventoryPolicy
            selectedOptions { name value }
            product { id handle title vendor status }
            inventoryItem {
              id tracked
              inventoryLevel(locationId: $location) { quantities(names: ["available", "on_hand", "committed"]) { name quantity } }
            }
          }
        }
      }
    GRAPHQL

    # location: the stock location's ID; by default the one of the stored
    # reading of the shop's references.
    def initialize(client: Client.new, location: References.latest.stock_location&.shop_id)
      @client = client
      @location = location
    end

    # Raises NotReadError where the inventory was not read completely, and
    # another Shopify::Error where the shop refuses to be asked at all.
    def call
      incomplete("the stored reading of the shop's entries names not exactly one active location of the shop's own. #{ENTRIES}") if @location.blank?

      found = {}
      name = cursor = nil
      MAX_PAGES.times do
        data = @client.query(QUERY, { "after" => cursor, "location" => @location }).data
        name = location_name(data)
        nodes, more, cursor = page(data)
        nodes.each { |node| variant(node).then { |row| found[row.variant_id] = row } }
        next if more

        check_count("variants", data["productVariantsCount"], found.size)
        check_count("products", data["productsCount"], found.each_value.map(&:product_id).uniq.size)
        return Reading.new(location_id: @location, location_name: name, variants: found.values.freeze)
      end
      incomplete("the list did not end after #{MAX_PAGES} pages.")
    rescue *FAILURES => e
      incomplete(e.message)
    end

    private

    def location_name(data)
      location = data["location"] if data.is_a?(Hash)
      incomplete("the shop does not know the stock location any more. #{ENTRIES}") unless location.is_a?(Hash) && location["id"] == @location
      incomplete("the stock location is not active in the shop any more. #{ENTRIES}") unless location["isActive"] == true
      incomplete("the stock location has no name.") if location["name"].blank?

      location["name"]
    end

    # [ the nodes, whether there are more, where they start ]
    def page(data)
      list = data["productVariants"]
      nodes = list["nodes"] if list.is_a?(Hash)
      incomplete("an answer has no list of variants.") unless nodes.is_a?(Array)
      info = list["pageInfo"]
      incomplete("an answer does not say whether there are more.") unless info.is_a?(Hash) && [ true, false ].include?(info["hasNextPage"])
      incomplete("an answer does not say where the next page starts.") if info["hasNextPage"] && info["endCursor"].blank?

      [ nodes, info["hasNextPage"], info["endCursor"] ]
    end

    def variant(node)
      node = {} unless node.is_a?(Hash)
      product = node["product"].is_a?(Hash) ? node["product"] : {}
      item = node["inventoryItem"].is_a?(Hash) ? node["inventoryItem"] : {}
      incomplete("a variant has no ID, position or inventory item.") unless node["id"].to_s.match?(ShopVariant::ID) && node["position"].is_a?(Integer) && item["id"].to_s.match?(ShopVariant::ITEM)
      unless product["id"].to_s.match?(ShopProduct::ID) && product["title"].present? && product["handle"].present? && product["status"].present? && product["vendor"]
        incomplete("a variant's product has no ID, handle, title, vendor or status.")
      end
      # Neither is guessed: a variant taken for one that stops at 0 would go on selling unseen.
      incomplete("a variant does not say whether it sells when it is out of stock.") unless POLICIES.include?(node["inventoryPolicy"])
      incomplete("a variant does not say whether its stock is counted.") unless [ true, false ].include?(item["tracked"])

      Variant.new(
        product_id: product["id"], handle: product["handle"], title: product["title"], vendor: product["vendor"], status: product["status"],
        variant_id: node["id"], position: node["position"], sku: node["sku"].presence, options: options(node["selectedOptions"]),
        policy: node["inventoryPolicy"], tracked: item["tracked"], inventory_item_id: item["id"], **level(item)
      )
    end

    def options(selected)
      incomplete("a variant has no option values.") unless selected.is_a?(Array) && selected.all? { |option| option.is_a?(Hash) && option["name"].present? && option["value"].present? }

      selected.map { |option| option.slice("name", "value") }
    end

    # No level: the shop does not stock the variant at the location. A level
    # states all three numbers or the reading is not complete.
    def level(item)
      incomplete("a variant does not say what the location has of it.") unless item.key?("inventoryLevel")
      level = item["inventoryLevel"]
      return { stocked: false, available: nil, on_hand: nil, committed: nil } if level.nil?

      quantities = level["quantities"] if level.is_a?(Hash)
      stated = Array(quantities).grep(Hash).to_h { |entry| [ entry["name"], entry["quantity"] ] }
      incomplete("a level does not state what is available, on hand and committed.") unless QUANTITIES.all? { |name| stated[name].is_a?(Integer) }

      { stocked: true, available: stated["available"], on_hand: stated["on_hand"], committed: stated["committed"] }
    end

    # The shop's own count, as of the last page. To have read more than it
    # counts is fine: one was deleted while the shop was read.
    def check_count(what, counted, read)
      count, precision = counted.values_at("count", "precision") if counted.is_a?(Hash)
      incomplete("the shop did not count its #{what} exactly.") unless precision == "EXACT" && count.is_a?(Integer)
      incomplete("the shop counts #{count} #{what}, and #{read} were read.") if count > read
    end

    def incomplete(why) = raise(NotReadError, "The shop's inventory was not read completely: #{why}")
  end
end
