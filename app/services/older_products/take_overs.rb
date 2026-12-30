require "digest"

module OlderProducts
  # The products that were taken in and whose stock is still the shop's, as
  # the page "Take the stock over" shows them (#51; docs/SHOPIFY.md, "Taking
  # over many"): per variant what the shop has, the units of the owner's own
  # that are proposed, what the supplier says and what the stock rule makes
  # of it. From the database alone; it writes nothing and asks nobody.
  #
  # The rule's outcome is asked of Stock::Policy with the ledger a take-over
  # would start (what the shop has counts as offered), never worked out here.
  class TakeOvers
    # ready: every variant's number was read within Preview::MAX_AGE, at the
    # location the stock is kept at. to_read: at least one was not.
    STAGES = %w[ready to_read].freeze

    # row: a Stock::Status::Row. holding: what StoreMate says, or
    # nil. proposal: the owner's own units to start from, or nil where the
    # page cannot propose a number. basis: why (BASES).
    Line = Data.define(:row, :holding, :proposal, :basis) do
      def variant = row.variant
      def id = variant.id
      def available = variant.shop_available

      # What the stock rule wants once this many units are stated as the owner's own.
      def outcome(own)
        Stock::Policy.call(purchased: own, offered: available, available: available, supplier: row.supplier)
      end

      # More units of the owner's own than the shop has: one may have been sold since the export was made.
      def more_than_shop? = !proposal.nil? && proposal.positive? && !available.nil? && proposal > available

      def shown
        [ variant.shopify_variant_id, available, variant.shop_read_at&.utc&.iso8601(6), variant.location_id, row.supplier.kind, row.supplier.quantity, row.supplier.successor_proposed, proposal, basis ]
      end
    end

    # export: the proposal is StoreMate's. none_bought: StoreMate, as of
    # today, names no purchase of the variant: 0. The others propose nothing:
    # no export in use or no reading there, one older than a day, a warehouse
    # nobody decided about (for a reading of the API only where a unit of the
    # variant is in it), purchases of the variant without a unit (for a
    # reading also with too few), the product named with a variant that
    # cannot be told, and, for a reading, units of it sold on no variant.
    BASES = %w[export none_bought no_export old_export undecided no_units not_told sold_unplaced].freeze
    # What a reading's doubt about a variant is here (Stock::Storemate::Holdings::DOUBTS).
    DOUBTS = { old: "old_export", undecided: "undecided", units_missing: "no_units", units_unassigned: "not_told", sales_unassigned: "sold_unplaced" }.freeze

    Row = Data.define(:link, :lines, :stage) do
      def id = link.shopify_product_id
      def number = link.number
      def title = link.title.presence || "Product #{number}"
      def prepared = link.prepared_product
      def units = lines.sum { |line| [ line.available.to_i, 0 ].max }
      def ready? = stage == "ready"
      # Units on offer that the supplier no longer delivers.
      def urgent? = lines.any? { |line| line.available.to_i.positive? && %i[sold_out closed].include?(line.row.supplier.kind) }
      # What the page showed of the row: a take-over that finds another leaves it alone.
      def signature = Digest::SHA256.hexdigest([ link.id, link.origin, prepared.hold, stage, lines.map(&:shown) ].to_json)[0, 24]
      # What Imports::Decisions#take_over_stock is told the person saw.
      def seen = lines.to_h { |line| [ line.id, line.variant.shop_read_at&.utc&.iso8601(6) ] }
    end

    def initialize(now: Time.current, export: Stock::Storemate::Holdings.current)
      @now = now
      @export = export
    end

    attr_reader :export

    # What is still on offer without a supplier first, then what is on offer, then the rest; by title.
    def rows
      @rows ||= links.map { |link| row(link) }.sort_by { |row| [ row.urgent? ? 0 : (row.units.positive? ? 1 : 2), row.title.downcase, row.id ] }
    end

    def at(stage) = rows.select { |row| row.stage == stage }
    def counts = STAGES.index_with { |stage| rows.count { |row| row.stage == stage } }
    # How many of the supplier's listings are behind these products: the app would read them regularly from then on.
    def listings
      variants = ShopVariant.where(shop_product: ShopProduct.awaiting_take_over).select(:prepared_variant_id)
      PreparedVariantSource.where(prepared_variant_id: variants).joins(:product_variant).distinct.count("product_variants.product_id")
    end

    def [](id) = (@by_id ||= rows.index_by(&:id))[id]

    private

    def links
      @links ||= ShopProduct.awaiting_take_over.where(origin: "existing").includes(prepared_product: :sources).select { |link| status.key?(link.id) }
    end

    # { shop_products.id => its rows of Stock::Status }
    def status
      @status ||= Stock::Status.rows(ShopVariant.where(shop_product: ShopProduct.awaiting_take_over).includes(:shop_product), now: @now).group_by { |row| row.variant.shop_product_id }
    end

    def row(link)
      lines = status.fetch(link.id).map { |found| line(link, found) }
      Row.new(link: link, lines: lines, stage: lines.all? { |line| read?(line.variant) } ? "ready" : "to_read")
    end

    def read?(variant)
      location && !variant.shop_available.nil? && variant.location_id == location && variant.shop_read_at && variant.shop_read_at >= @now - Shopify::Preview::MAX_AGE
    end

    def location
      return @location if defined?(@location)

      @location = Shopify::References.latest.stock_location&.shop_id
    end

    def line(link, found)
      holding = export&.for(found.variant)
      basis = basis(found.variant, holding)
      proposal = { "export" => holding&.proposal, "none_bought" => 0 }[basis]
      Line.new(row: found, holding: holding, proposal: proposal, basis: basis)
    end

    def basis(variant, holding)
      return "no_export" if export.nil?
      return "undecided" unless export.counted?
      return "old_export" if export.upload.old?
      return DOUBTS.fetch(holding.doubt) if holding&.doubt
      return holding.units.zero? ? "no_units" : "export" if holding

      export.not_told?(variant) ? "not_told" : "none_bought"
    end
  end
end
