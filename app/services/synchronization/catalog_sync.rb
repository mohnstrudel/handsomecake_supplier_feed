module Synchronization
  # Scans the supplier's newest-first catalog incrementally.
  #
  # Incremental mode (a checkpoint exists):
  #   1. start at the newest catalog page;
  #   2. create a pending stub for every unknown product;
  #   3. the boundary is reached after `boundary_run_length` consecutive
  #      products that the last complete scan already confirmed;
  #   4. then scan `extra_pages` further pages to catch reordered or delayed
  #      listings. Behind the boundary an unknown product is registered only
  #      once a confirmed product is seen *after* it: that proves it sits
  #      inside the range already covered, so it really is a newcomer, and it
  #      also shows the boundary was not solid, so another page is required.
  #      Unknown products with nothing known behind them are older than
  #      anything ever scanned. They are neither registered nor followed:
  #      the historical catalog is imported only on explicit request;
  #   5. only then is the scan complete and a new checkpoint returned.
  #
  # Initial mode (no checkpoint yet, or requested explicitly) scans a fixed
  # number of pages or up to a named boundary product. The full historical
  # catalog is never walked unless the operator asks for that many pages.
  #
  # Any failure raises: the caller records it and leaves the checkpoint alone.
  # Stubs created before the failure are kept; they are simply not "confirmed"
  # and so cannot act as a boundary for a later scan.
  class CatalogSync
    Result = Data.define(:checkpoint, :pages_scanned, :discovered, :stop_reason)
    # unknown: entries on the page not confirmed by the last complete scan;
    # interleaved: behind the boundary, one of them was listed in front of a confirmed product.
    PageOutcome = Data.define(:unknown, :interleaved)

    def initialize(supplier:, adapter:, sync_run:, options: {})
      @supplier = supplier
      @adapter = adapter
      @run = sync_run
      @options = options.to_h.symbolize_keys
      @identity = ProductIdentity.new(supplier)
      @checkpoint = supplier.checkpoint
      @scan_started_at = Time.current
      @identities = []
      @discovered = 0
      @position = 0
      # Unknown entries seen behind the boundary, waiting for a confirmed product to follow them.
      @unplaced = []
      @gap = 0
    end

    def call
      url = @adapter.catalog_start_url
      start_url = url
      visited = Set.new
      pages = 0
      stop_reason = nil

      loop do
        raise IncompleteScanError, "Catalog pagination loops back to #{url}" if visited.include?(url)

        visited << url
        page = @adapter.discover_products(url)
        pages += 1
        outcome = process_page(page)
        @run.bump(:pages_scanned)
        @run.save!
        EventLog.info("catalog.page", supplier: @supplier.slug, page: page.page_number, entries: page.entries.size,
                                      unknown: outcome.unknown, interleaved: outcome.interleaved)

        stop_reason = stop_reason_after(pages, outcome)
        break if stop_reason

        if page.next_page_url.blank?
          stop_reason = "catalog_end"
          break
        end
        if pages >= page_limit
          raise IncompleteScanError, limit_message(pages)
        end

        url = page.next_page_url
      end

      if @unplaced.any?
        EventLog.info("catalog.beyond_coverage", supplier: @supplier.slug, skipped: @unplaced.size,
                                                 note: "older than anything scanned so far; not registered")
      end

      Result.new(
        checkpoint: Checkpoint.build(completed_at: Time.current, catalog_url: start_url, mode: mode, pages_scanned: pages,
                                     identities: @identities, sync_run_id: @run.id),
        pages_scanned: pages, discovered: @discovered, stop_reason: stop_reason
      )
    end

    def mode
      @mode ||= @options[:mode].to_s == "initial" || @checkpoint.blank? ? "initial" : "incremental"
    end

    private

    def initial? = mode == "initial"

    def until_identity
      @until_identity ||= begin
        value = @options[:until].to_s.strip
        value.empty? ? nil : (@adapter.canonical_product_url(value) || value)
      end
    end

    def page_limit
      @page_limit ||=
        if initial? && @options[:pages].to_i.positive? then @options[:pages].to_i
        elsif initial? && until_identity then max_pages
        elsif initial? then FeedSettings.sync_initial_pages
        else max_pages
        end
    end

    def max_pages = (@options[:max_pages] || FeedSettings.sync_max_pages).to_i
    def extra_pages = (@options[:extra_pages] || FeedSettings.sync_extra_pages).to_i
    def boundary_run_length = [ (@options[:boundary_run_length] || FeedSettings.sync_boundary_run_length).to_i, 1 ].max

    def process_page(page)
      unknown = 0
      interleaved = false

      Product.transaction do
        page.entries.each do |entry|
          next if @identities.include?(entry.identity)

          @identities << entry.identity
          @until_seen = true if until_identity && [ entry.external_id, entry.url ].include?(until_identity)
          position = @position
          @position += 1

          if hold_back?(entry)
            @unplaced << [ entry, position ]
            @gap += 1
            unknown += 1
            next
          end

          product, created = register(entry, position)
          # A product known only from a scan that never completed is not confirmed
          # and therefore cannot be (part of) a boundary.
          if !created && @checkpoint.confirmed?(product)
            if @boundary_reached && @gap.positive?
              interleaved = true
              @unplaced.each { |held, held_position| register(held, held_position) }
              @unplaced.clear
            end
            @gap = 0
            @confirmed_run = @confirmed_run.to_i + 1
            @boundary_reached = true if @confirmed_run >= boundary_run_length
          else
            unknown += 1
            @confirmed_run = 0
            @gap += 1 if @boundary_reached
          end
        end
      end

      PageOutcome.new(unknown: unknown, interleaved: interleaved)
    end

    # Behind the boundary of an incremental scan, a product we have never seen
    # is not registered until a confirmed product follows it.
    def hold_back?(entry)
      return false if initial? || !@boundary_reached

      @identity.locate(external_id: entry.external_id, url: entry.url).compact.empty?
    end

    def register(entry, position)
      product, created = upsert(entry, position)
      if created
        @discovered += 1
        @run.bump(:products_discovered)
      end
      [ product, created ]
    end

    def stop_reason_after(pages, outcome)
      if initial?
        return "boundary_product" if until_identity && @until_seen
        return "page_limit" if !until_identity && pages >= page_limit

        return nil
      end

      return nil unless @boundary_reached

      if @extra_remaining.nil?
        # The boundary was reached on this page; the extra pages start with the next one.
        @extra_remaining = extra_pages
      elsif outcome.interleaved
        # New products mixed in behind the boundary: it was not as solid as it looked.
        @extra_remaining = extra_pages
      else
        @extra_remaining -= 1
      end
      @extra_remaining <= 0 ? "boundary" : nil
    end

    def limit_message(pages)
      if initial?
        "Boundary product #{until_identity.inspect} was not found within #{pages} catalog pages"
      else
        "No previously synchronised boundary was found within #{pages} catalog pages (SYNC_MAX_PAGES). " \
          "Run an initial synchronisation with an explicit page count to re-establish the checkpoint."
      end
    end

    def upsert(entry, position)
      product, created = @identity.find_or_create(
        external_id: entry.external_id, url: entry.url,
        attributes: {
          original_title: entry.title, thumbnail_url: entry.thumbnail_url, discovery_position: position,
          first_seen_at: @scan_started_at, last_seen_at: @scan_started_at, extraction_status: "pending",
          first_picture_at: picture_time(entry), raw_data: { "catalog" => card(entry) }
        }
      )
      refresh_known(product, entry) unless created
      [ product, created ]
    end

    # What the catalog card itself shows. Compared card-to-card between scans,
    # never against the detail page, whose wording may legitimately differ.
    def card(entry)
      entry.raw.merge("title" => entry.title).compact
    end

    # When the card's picture was uploaded, as its address says; nil where it does not.
    def picture_time(entry)
      FirstPicture.read(@supplier, external_id: entry.external_id, urls: [ entry.thumbnail_url ])
    end

    # A known product seen again: note the sighting, and if the catalog card
    # itself changed (title or listed price) ask for a detail refetch.
    def refresh_known(product, entry)
      previous = product.raw_data["catalog"] || {}
      current = card(entry)
      differs = ->(key) { previous[key].present? && current[key].present? && previous[key] != current[key] }
      card_changed = product.published? && (differs.call("title") || differs.call("listed_price"))

      updates = { last_seen_at: @scan_started_at, raw_data: product.raw_data.merge("catalog" => current) }
      updates[:thumbnail_url] = entry.thumbnail_url if product.thumbnail_url.blank? && entry.thumbnail_url.present?
      updates[:original_title] = entry.title if !product.published? && entry.title.present?
      # A delisted product that shows up in the catalog again deserves a fresh look too.
      updates[:refetch_requested_at] = @scan_started_at if (card_changed || product.delisted?) && product.refetch_requested_at.nil?
      updates.merge!(consecutive_not_found: 0, not_found_counted_at: nil) if product.consecutive_not_found.positive?
      product.update!(updates)
      FirstPicture.note(product, picture_time(entry))
    end
  end
end
