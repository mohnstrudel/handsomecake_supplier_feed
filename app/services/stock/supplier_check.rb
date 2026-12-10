module Stock
  # Reads the known listings again that the stock rule rests on, a batch at
  # a time, through the synchronisation: Synchronization::Runner in refresh
  # mode, with its lock per supplier, its throttle, the robots policy and
  # NOT_FOUND_THRESHOLD. First the listings behind variants whose stock the
  # import manages, then those of the other prepared products, each when its
  # last reading is older than STOCK_CHECK_AFTER_HOURS. Every other listing
  # stays with suppliers:refresh_existing.
  #
  #   Stock::SupplierCheck.new.call   # => [SyncRun, …]
  #
  # Like every synchronisation it asks no model, prepares nothing and writes
  # nothing to the shop: what it reads is the supplier's data, and the stock
  # rule reads that later. Nothing schedules it (bin/rails
  # stock:check_suppliers is what a scheduler would call).
  class SupplierCheck
    def initialize(batch_size: FeedSettings.stock_check_batch_size, after: FeedSettings.stock_check_after_hours.hours, trigger: "cli", now: Time.current)
      @batch_size = batch_size
      @after = after
      @trigger = trigger
      @now = now
    end

    def call
      due.group_by(&:supplier).filter_map do |supplier, products|
        next unless supplier.active?

        ids = products.map(&:id)
        Synchronization::Runner.new(supplier, mode: "refresh", trigger: @trigger, options: { product_ids: ids, detail_limit: ids.size }).call
      end
    end

    # The listings this run reads, in the order they are due: those behind
    # managed variants first.
    def due
      managed = self.class.managed_listings
      others = (PreparedProductSource.joins(:prepared_product).where.not(prepared_products: { state: "excluded" }).distinct.pluck(:product_id) +
                PreparedVariantSource.joins(:product_variant, prepared_variant: :prepared_product).where.not(prepared_products: { state: "excluded" })
                                     .distinct.pluck("product_variants.product_id")).uniq - managed
      first = waiting(managed).limit(@batch_size).to_a
      (first + waiting(others).limit(@batch_size - first.size).to_a).first(@batch_size)
    end

    # The listings behind variants whose stock the import manages.
    def self.managed_listings
      PreparedVariantSource.joins(:product_variant, prepared_variant: :shop_variant).merge(ShopVariant.managed).distinct.pluck("product_variants.product_id")
    end

    private

    def waiting(ids)
      Product.where(id: ids).published.not_delisted.includes(:supplier)
             .where("products.last_scraped_at IS NULL OR products.last_scraped_at < ?", @now - @after)
             .order(Arel.sql("products.last_scraped_at ASC NULLS FIRST, products.id ASC"))
    end
  end
end
