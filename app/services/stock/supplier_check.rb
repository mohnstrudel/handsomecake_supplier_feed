module Stock
  # Reads the known listings again that the stock rule rests on, a batch at
  # a time, through the synchronisation: Synchronization::Runner in refresh
  # mode, with its lock per supplier, its throttle, the robots policy and
  # NOT_FOUND_THRESHOLD. First the listings behind variants whose stock the
  # import manages, then those of the other prepared products (but not of a
  # product taken in for its stock whose stock nobody took over yet, #51: no
  # rule reads those listings), each when its
  # last reading is older than STOCK_CHECK_AFTER_HOURS. Every other listing
  # stays with the refresh of known listings (the daily run's job listings,
  # or suppliers:refresh_existing by hand).
  #
  #   Stock::SupplierCheck.new.call   # => [SyncRun, …]
  #
  # Like every synchronisation it asks no model, prepares nothing and writes
  # nothing to the shop: what it reads is the supplier's data, and the stock
  # rule reads that later. The daily run (Daily::Run, job stock_listings)
  # starts it every morning; bin/rails stock:check_suppliers starts it by
  # hand.
  #
  # max_runtime: the seconds the whole check may take, for every supplier
  # together; each runner gets what is left of them when it begins. Without
  # it each runner keeps its own limit (SYNC_MAX_RUNTIME_SECONDS).
  # not_attempted_since: a listing whose reading was begun at or after this
  # moment is left out, so that a check that goes on later reads none twice.
  #
  # A listing whose "not found" would not count yet is left out
  # (Synchronization::NotFoundCount: less than four hours after the answer
  # counted last, #110); the refresh leaves it out as well.
  # Stock::NotFoundCheck reads it again once an answer counts, where the
  # import keeps stock behind it; otherwise it is read on a later day.
  class SupplierCheck
    # A runner is never given less: a limit of 0 would be none at all.
    MIN_RUNTIME = 0.001

    def initialize(batch_size: FeedSettings.stock_check_batch_size, after: FeedSettings.stock_check_after_hours.hours, trigger: "cli", now: Time.current,
                   max_runtime: nil, not_attempted_since: nil)
      @batch_size = batch_size
      @after = after
      @trigger = trigger
      @now = now
      @max_runtime = max_runtime
      @not_attempted_since = not_attempted_since
    end

    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      due.group_by(&:supplier).filter_map do |supplier, products|
        next unless supplier.active?

        ids = products.map(&:id)
        options = { product_ids: ids, detail_limit: ids.size }
        options[:max_runtime] = [ @max_runtime - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started), MIN_RUNTIME ].max if @max_runtime
        Synchronization::Runner.new(supplier, mode: "refresh", trigger: @trigger, options: options).call
      end
    end

    # The listings this run reads, in the order they are due: those behind
    # managed variants first.
    def due
      managed = self.class.managed_listings
      prepared = PreparedProduct.prepared_for_shop.where.not(state: "excluded")
      others = (PreparedProductSource.joins(:prepared_product).merge(prepared).distinct.pluck(:product_id) +
                PreparedVariantSource.joins(:product_variant, prepared_variant: :prepared_product).merge(prepared)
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
      scope = Product.where(id: ids).published.not_delisted.includes(:supplier)
                     .where("products.last_scraped_at IS NULL OR products.last_scraped_at < ?", @now - @after)
      scope = scope.where("products.last_attempted_at IS NULL OR products.last_attempted_at < ?", @not_attempted_since) if @not_attempted_since
      scope = Synchronization::NotFoundCount.countable(scope, @now)
      scope.order(Arel.sql("products.last_scraped_at ASC NULLS FIRST, products.id ASC"))
    end
  end
end
