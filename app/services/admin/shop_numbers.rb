module Admin
  # The dashboard's numbers about the shop, from the database alone: what
  # the import and its pushes recorded. Nothing here asks the shop. A number
  # that links to a list is counted with that list's filter
  # (Admin::ShopLinks), and the status last read by the rules of the section
  # "Shop" (ShopPush.latest_states, #status_of, #read_at). Shop import takes
  # its state counts, its successor proposals, its franchises to confirm and
  # the time of the stock's reading from here too, so that the two pages
  # cannot count two ways. The products taken in for their stock alone (#51)
  # are in none of these numbers: they are neither prepared nor pushed.
  class ShopNumbers
    # Of the products in the shop, without those it no longer has (#gone): how many had which status when a push
    # last read them ({ "ACTIVE" => 3, "DRAFT" => 1 }), how many no push has
    # read, and the time of the oldest of these readings.
    Readings = Data.define(:statuses, :unread, :oldest)

    # The listings of the feed that are not delisted, whatever became of
    # them in the import: an excluded one counts.
    def listings = @listings ||= Product.not_delisted.count

    # The listings whose details were read, that are not delisted and that
    # no prepared product is made from: what Shop import says is not
    # prepared yet.
    def not_prepared
      @not_prepared ||= Product.published.not_delisted.where.not(id: PreparedProductSource.select(:product_id)).count
    end

    def prepared = tabs.total
    def ready = states.fetch("ready", 0)
    def excluded = states.fetch("excluded", 0)
    # Prepared products a person has to look at, without those active in the shop (#180), and those a step failed on.
    def review = states.fetch("review", 0)
    def failed = states.fetch("failed", 0)

    # { "ready" => 5, "review" => 3, … }: one grouped query for every state.
    def states = tabs.counts

    # Prepared products with an open successor proposal, on either side.
    def successors_proposed = @successors_proposed ||= PreparedProduct.successor_proposed.count

    # Franchises a model named that no person confirmed yet.
    def franchises_to_confirm = @franchises_to_confirm ||= Franchise.proposed.count

    # Main or side (#121; docs/IMPORT.md, "The distance of side products").
    # Whether a person sorted a franchise as main: until then the scheduled
    # run keeps no distance, and the two numbers below say nothing about it.
    def main_franchise?
      return @main_franchise if defined?(@main_franchise)

      @main_franchise = Imports::Standing.any_main?
    end

    # Whether the app knows any franchise: without one there is none to mark.
    def franchises? = Franchise.exists?

    # Franchises nobody sorted into main or side that the page "Franchises"
    # asks to sort: its own number (Admin::FranchiseList#unsorted).
    def franchises_not_sorted = franchise_list.unsorted
    def franchise_list = @franchise_list ||= FranchiseList.new

    # Side products that waited 14 days for their turn in the scheduled run
    # and are a person's to decide: what Shop import lists under that reason
    # (Imports::Automation::DraftCheck#waited).
    def side_waited_out = @side_waited_out ||= Imports::Automation::DraftCheck.new.waited.count

    # When the shop's stock was last read for any variant, or nil.
    def stock_read_at
      return @stock_read_at if defined?(@stock_read_at)

      @stock_read_at = ShopVariant.maximum(:shop_read_at)
    end

    # Prepared products with a link to a product of the shop, by origin, and
    # those whose latest push left something open.
    def in_shop = shop("yes")
    def created = shop("created")
    def existing = shop("existing")
    def something_open = shop("open")

    # Prepared products whose product the shop no longer had when a push last
    # looked (#171), but for those a person excluded since.
    def gone = shop("gone")

    # Ready, and without a link: an excluded product is never ready.
    def ready_not_in_shop = @ready_not_in_shop ||= ShopLinks.prepared(PreparedProduct.in_state("ready"), "no").count

    def readings
      @readings ||= begin
        links = ShopProduct.not_missing.where(prepared_product_id: PreparedProduct.prepared_for_shop.select(:id)).pluck(:prepared_product_id, :shopify_product_id)
        states = ShopPush.latest_states(links.map(&:first))
        read = links.filter_map { |prepared, shop_id| states[prepared] if states[prepared]&.status_of(shop_id) }
        Readings.new(statuses: read.map(&:product_status).tally, unread: links.size - read.size, oldest: read.map(&:read_at).min)
      end
    end

    private

    def tabs = @tabs ||= PreparedProduct.prepared_for_shop.tabs

    def shop(filter) = (@shop ||= {})[filter] ||= ShopLinks.prepared(PreparedProduct.prepared_for_shop, filter).count
  end
end
