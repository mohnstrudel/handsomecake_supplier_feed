module Stock
  # Reads what the shop has of every variant the import knows, at the
  # location the import keeps it at, and records it (docs/SHOPIFY.md,
  # "Stock"). Queries only: nothing is written to the shop, and what a
  # maintenance run would write follows from the records (Stock::Status).
  #
  # The daily run (Daily::Run, job shop_stock) starts it every morning, and
  # bin/rails stock:reconcile and the admin interface (StockReconciliationJob)
  # by hand. It catches up with what webhooks did not bring, and is the only
  # reading where no webhook was entered. scope: the variants to read, all
  # unless told otherwise.
  class Reconciliation
    Result = Data.define(:read, :recorded, :unknown, :not_stocked)

    def initialize(client: Shopify::Client.new, now: Time.current)
      @client = client
      @now = now
    end

    def call(scope = ShopVariant.all)
      location = Shopify::References.latest.stock_location&.shop_id
      raise Shopify::Error, "The shop has not exactly one active location of its own: the stock was not read." if location.nil?

      variants = scope.order(:id).to_a
      unknown = []
      not_stocked = []
      recorded = 0
      # A managed variant is read where the import keeps its stock.
      variants.group_by { |variant| variant.location_id || location }.each do |at, group|
        levels = Shopify::StockLevels.read(group.map(&:inventory_item_id), location: at, client: @client, now: @now)
        group.each do |variant|
          if !levels.key?(variant.inventory_item_id) then unknown << variant
          elsif (level = levels[variant.inventory_item_id]).nil? then not_stocked << variant
          elsif variant.record_shop_quantity!(level.available, at: level.updated_at, via: "reading", location: at, read_at: @now) then recorded += 1
          end
        end
      end
      EventLog.info("stock.reconciled", read: variants.size, recorded: recorded, unknown: unknown.size, not_stocked: not_stocked.size)
      Result.new(read: variants.size, recorded: recorded, unknown: unknown, not_stocked: not_stocked)
    end
  end
end
