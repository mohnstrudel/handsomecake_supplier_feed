module Synchronization
  # Fetches, parses and persists one product. A failed reading is isolated to
  # the product: it is recorded on its row and reported as :failed, leaving
  # every other product untouched. Only supplier-wide refusals (blocked,
  # robots.txt, rate limiting) propagate, because continuing would be pointless
  # or impolite.
  class ProductSync
    Result = Data.define(:outcome, :product, :changes, :error) do
      def failed? = outcome == :failed
    end

    SUPPLIER_WIDE_ERRORS = [ Http::BlockedError, Http::RobotsDisallowedError, Http::RateLimitedError ].freeze

    def initialize(supplier:, adapter: nil, sync_run: nil)
      @supplier = supplier
      @adapter = adapter || supplier.adapter_instance
      @sync_run = sync_run
    end

    # Reads the supplier's page. recheck_images: ignore earlier image checks
    # and verify the gallery again.
    def call(product, recheck_images: false)
      product.update_columns(last_attempted_at: Time.current)
      previous = recheck_images ? nil : product.snapshot&.auxiliary
      source = @adapter.fetch_product_source(product.source_url, previous: previous)
      persist(product, source, "product.synced") do |current, data|
        ProductSnapshot.store!(current, source)
        ProductPersister.new(current, data, sync_run: @sync_run).save!
      end
    rescue *SUPPLIER_WIDE_ERRORS
      raise
    rescue Http::NotFoundError => e
      not_found(product, e)
    rescue Http::Error, Suppliers::Error, Synchronization::Error, ActiveRecord::ActiveRecordError, JSON::ParserError => e
      failure(product, e)
    end

    # Re-runs the parser on the stored snapshot, the page the last reading
    # stored. No request reaches the supplier, and it is not a reading
    # (ProductPersister#reparse!).
    #
    # A re-parse that fails changes nothing on the product: a parser that
    # cannot read the stored page says nothing about the supplier's listing,
    # whose last reading stored that page because it could be read. Taken
    # for a failed reading, it would stop the stock rule and say on the page
    # that a fetch failed. The person who asked sees the error, the log has
    # it, and a reading the parser cannot read is a failed reading.
    def reparse(product)
      snapshot = product.snapshot
      return Result.new(outcome: :failed, product: product, changes: [], error: Synchronization::Error.new("No stored snapshot to parse")) unless snapshot

      persist(product, snapshot.to_source, "product.reparsed") do |current, data|
        ProductPersister.new(current, data, sync_run: @sync_run).reparse!
      end
    rescue Suppliers::Error, Synchronization::Error, ActiveRecord::ActiveRecordError, JSON::ParserError => e
      EventLog.warn("product.reparse_failed", supplier: @supplier.slug, product: product.id, error: e.class.name, message: e.message.truncate(300))
      Result.new(outcome: :failed, product: product, changes: [], error: e)
    end

    private

    # Parses the page, settles which product it is, and writes in one
    # transaction what the block writes, given that product and its data.
    def persist(product, source, event)
      data = @adapter.parse_product(source)
      product = reconcile_identity(product, data)

      result = Product.transaction { yield product, data }

      EventLog.info(event, supplier: @supplier.slug, product: product.id, external_id: product.external_id,
                           outcome: result.outcome, changes: result.changes.size, warnings: data.warnings.size)
      Result.new(outcome: result.outcome, product: product, changes: result.changes, error: nil)
    end

    # The page is the authority on the product's ID and canonical URL.
    def reconcile_identity(product, data)
      if product.external_id.present? && data.external_id.present? && product.external_id != data.external_id
        raise IdentityConflictError, "#{product.source_url} now serves product #{data.external_id}, expected #{product.external_id}"
      end

      canonical = data.canonical_url && @adapter.canonical_product_url(data.canonical_url)
      identity = ProductIdentity.new(@supplier)
      by_id, by_url = identity.locate(external_id: data.external_id, url: canonical)

      if by_id && by_id != product
        # `product` is a URL-only stub of a product we already track by ID.
        raise IdentityConflictError, "#{product.source_url} duplicates product ##{by_id.id}" if product.external_id.present?

        by_id.update_columns(first_seen_at: [ by_id.first_seen_at, product.first_seen_at ].min)
        FirstPicture.note(by_id, product.first_picture_at)
        product.destroy!
        product = by_id
      end

      old_url = product.source_url
      product = identity.adopt(product, by_url, external_id: data.external_id, url: canonical)
      if canonical.present? && old_url != product.source_url && product.published?
        product.changes_log.create!(sync_run: @sync_run, change_type: "source_url_change", field_name: "source_url",
                                    previous_value: old_url, new_value: product.source_url, detected_at: Time.current)
      end
      product
    end

    def not_found(product, error)
      now = Time.current
      # An answer closer to the one counted before it than
      # NotFoundCount::GAP does not count: one outage of the supplier, asked
      # about several times, is one answer. It is still a failed reading.
      counted = NotFoundCount.counts?(product, now)
      count = product.consecutive_not_found + (counted ? 1 : 0)
      attributes = { consecutive_not_found: count, consecutive_failures: product.consecutive_failures + 1, last_error: error_payload(error) }
      attributes[:not_found_counted_at] = now if counted

      # One missing page proves nothing. Only repeated "not found" answers on
      # separate attempts, hours apart, flag the product as delisted, and
      # nothing is deleted.
      if counted && count >= FeedSettings.not_found_threshold && !product.delisted?
        attributes[:delisted_at] = now
        Product.transaction do
          if product.published?
            product.changes_log.create!(sync_run: @sync_run, change_type: "delisted", field_name: "delisted_at",
                                        previous_value: { "availability" => product.availability },
                                        new_value: { "consecutive_not_found" => count }, detected_at: Time.current)
            attributes[:availability] = "discontinued"
            attributes[:content_changed_at] = Time.current
          end
          product.update!(attributes)
        end
      else
        attributes[:extraction_status] = "failed" unless product.published?
        product.update!(attributes)
      end

      EventLog.warn("product.not_found", supplier: @supplier.slug, product: product.id, consecutive: count, counted: counted)
      Result.new(outcome: :failed, product: product, changes: [], error: error)
    end

    def failure(product, error)
      if product.persisted? && !product.destroyed?
        attributes = { last_error: error_payload(error), consecutive_failures: product.consecutive_failures + 1 }
        # Existing good data is kept; only products that never had details become "failed".
        attributes[:extraction_status] = "failed" unless product.published?
        attributes[:needs_review] = true unless product.published?
        product.update_columns(attributes.merge(updated_at: Time.current))
      end

      EventLog.warn("product.failed", supplier: @supplier.slug, product: product.id, error: error.class.name, message: error.message.truncate(300))
      Result.new(outcome: :failed, product: product, changes: [], error: error)
    end

    def error_payload(error)
      { "class" => error.class.name, "message" => error.message.to_s.truncate(500), "at" => Time.current.utc.iso8601,
        "status" => (error.status if error.respond_to?(:status)) }.compact
    end
  end
end
