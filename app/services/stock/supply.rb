module Stock
  # What the supplier says about prepared variants, as far as their stock is
  # concerned: read from the listings behind them (prepared_variant_sources,
  # product_variants, products), from the database alone. Nothing here
  # fetches a page; Stock::SupplierCheck, a maintenance run and a run that
  # would create a product do that, through the synchronisation.
  #
  #   Stock::Supply.new.for(prepared.active_variants)   # => { variant ID => SupplierState }
  #
  # One listing, in this order:
  #
  # * gone (delisted after NOT_FOUND_THRESHOLD "not found" answers): closed.
  #   First, because gone is made of readings that failed, and nothing reads
  #   a gone listing again;
  # * the last reading failed: unknown, also where the listing was shown as
  #   closed before. A listing that could not be read is never closed, and so
  #   never 0 (decision 7 of #51's plan, 2026-12-13): one or two "not found"
  #   answers lower nothing;
  # * closed (availability "discontinued"): closed, whatever the age of the
  #   reading;
  # * it was never read, or not within STOCK_SUPPLIER_MAX_AGE_HOURS: unknown;
  # * the variant or the listing is out of stock, or the supplier states 0
  #   units: sold out;
  # * pre-order or in stock: it delivers, with the units the supplier
  #   states, where it states some;
  # * anything else: unknown.
  #
  # Closed stays a kind of its own: it is a fact about the listing. What
  # follows from it is Stock::Policy's, which treats it like sold out (owner,
  # 2026-12-11, confirmed 2026-12-13).
  #
  # A prepared variant made of several listings (a base and add-ons)
  # delivers only when every one of them does. The first of these that
  # applies to any of its listings decides: sold out, closed, unknown,
  # delivers. Its units are the fewest any of them states. Where it is
  # unknown only because readings are too old, the state names those
  # listings (SupplierState#stale): a run that would create the product
  # reads them again (Shopify::ListingReading).
  #
  # Stated units that several prepared variants draw from are shared out:
  # each gets the stated number divided by how many active prepared variants
  # draw from it, rounded down, so that together they never offer more than
  # the supplier has. A number the supplier states for its listing as a
  # whole (and not for the variant) is shared among every prepared variant
  # drawing from any variant of that listing.
  #
  # A state that is sold out or closed is marked where a successor listing
  # is proposed for the variant's product and the proposal holds the stock
  # (an open row of successor_candidates that SuccessorCandidate#holds_stock?,
  # decision 2 of #51's plan): the stock rule leaves it alone until the
  # proposal is decided. A proposal holds for a pre-order that closed; for a
  # listing that was no pre-order only where the step stored at least one
  # identical or similar photo (owner, 2026-12-13, on #68: "if a photo
  # matches, it is the same figure"). One that does not hold leaves the rule
  # as it is and says so in the detail. Nothing here compares photos or
  # titles: it reads the rows. A joined product's paired variants read the
  # new listing (#20 replaced their base source), so they are not closed in
  # the first place.
  class Supply
    # Which kind decides when the listings behind a variant disagree.
    PRECEDENCE = %i[sold_out closed unknown can_deliver].freeze
    DELIVERING = %w[preorder in_stock].freeze
    # Which kinds a proposed successor marks (Stock::Policy::HELD holds them).
    PROPOSABLE = Policy::HELD

    def initialize(now: Time.current, max_age: FeedSettings.stock_supplier_max_age_hours.hours)
      @now = now
      @max_age = max_age
    end

    def for(variants)
      variants = Array(variants)
      sources = PreparedVariantSource.where(prepared_variant_id: variants.map(&:id)).includes(product_variant: :product).to_a
      shares = sharing(sources)
      grouped = sources.group_by(&:prepared_variant_id)
      proposals = SuccessorCandidate.open.where(prepared_product_id: variants.map(&:prepared_product_id).uniq).select(:id, :prepared_product_id, :basis, :evidence).to_a
      @proposed = proposals.select(&:holds_stock?).to_set(&:prepared_product_id)
      @not_holding = proposals.reject(&:holds_stock?).to_set(&:prepared_product_id) - @proposed
      variants.to_h { |variant| [ variant.id, combine(variant, grouped[variant.id].to_a, shares) ] }
    end

    def of(variant) = self.for([ variant ]).fetch(variant.id)

    private

    def combine(variant, sources, shares)
      return state(:unknown, nil, nil, "No listing of the supplier is behind the variant.") if sources.empty?

      states = sources.map { |source| listing(source.product_variant, shares) }
      kind = PRECEDENCE.detect { |candidate| states.any? { |found| found.kind == candidate } }
      deciding = states.select { |found| found.kind == kind }
      read_at = states.map(&:read_at).then { |times| times.any?(&:nil?) ? nil : times.min }
      quantity = kind == :can_deliver ? states.filter_map(&:quantity).min : nil
      detail = deciding.map(&:detail).uniq.join(" ")
      listings = deciding.flat_map(&:listings).uniq
      if PROPOSABLE.include?(kind) && @proposed.include?(variant.prepared_product_id)
        detail = "#{detail} A successor listing is proposed for the product: the stock stays until that is decided."
        return state(kind, quantity, read_at, detail, listings, [], successor_proposed: true)
      end
      if PROPOSABLE.include?(kind) && @not_holding.include?(variant.prepared_product_id)
        detail = "#{detail} A successor listing is proposed, but no photo of the two agrees: the stock follows the rule."
      end

      # Only where nothing but the age of readings leaves it unknown does a reading decide it.
      stale = kind == :unknown && deciding.all? { |found| found.stale.any? } ? listings : []
      state(kind, quantity, read_at, detail, listings, stale)
    end

    def listing(supplier_variant, shares)
      product = supplier_variant.product
      read_at = product.last_scraped_at
      own = [ product.id ]
      if product.delisted?
        return state(:closed, nil, read_at, "The listing is gone (since #{product.delisted_at.to_date.iso8601}).", own)
      end
      return state(:unknown, nil, read_at, "The last reading of the listing failed.", own) if product.last_error.present?
      return state(:closed, nil, read_at, "The listing is closed.", own) if product.availability == "discontinued"
      return state(:unknown, nil, nil, "The listing was never read.", own) if read_at.nil?
      return state(:unknown, nil, read_at, "The listing was last read on #{read_at.utc.iso8601}.", own, own) if read_at < @now - @max_age

      stated, pool = stated(supplier_variant, product)
      if supplier_variant.availability == "out_of_stock" || product.availability == "out_of_stock" || stated&.zero?
        return state(:sold_out, nil, read_at, "The supplier sold out.", own)
      end
      unless DELIVERING.include?(product.availability)
        return state(:unknown, nil, read_at, "The listing says nothing usable about its availability (#{product.availability}).", own)
      end

      share = stated && stated / shares.fetch(pool, 1)
      words = stated.nil? ? "states no number" : "states #{stated}#{" for #{shares.fetch(pool, 1)} variants" if shares.fetch(pool, 1) > 1}"
      state(:can_deliver, share, read_at, "The supplier delivers (#{product.availability.tr('_', ' ')}) and #{words}.", own)
    end

    # The units the supplier states, and what they are stated for.
    def stated(supplier_variant, product)
      return [ supplier_variant.stock_quantity, [ :variant, supplier_variant.id ] ] unless supplier_variant.stock_quantity.nil?
      return [ product.stock_quantity, [ :product, product.id ] ] unless product.stock_quantity.nil?

      [ nil, nil ]
    end

    # How many active prepared variants draw from each stated number.
    def sharing(sources)
      products = sources.map { |source| source.product_variant.product_id }.uniq
      return {} if products.empty?

      drawing = PreparedVariantSource.joins(:prepared_variant, :product_variant)
                                     .where(prepared_variants: { status: "active" }, product_variants: { product_id: products })
                                     .pluck(:prepared_variant_id, :product_variant_id, "product_variants.product_id")
      by_variant = drawing.group_by { |row| [ :variant, row[1] ] }
      by_product = drawing.group_by { |row| [ :product, row[2] ] }
      by_variant.merge(by_product).transform_values { |rows| [ rows.map(&:first).uniq.size, 1 ].max }
    end

    def state(kind, quantity, read_at, detail, listings = [], stale = [], successor_proposed: false)
      SupplierState.new(kind: kind, quantity: quantity, read_at: read_at, detail: detail, listings: listings, stale: stale, successor_proposed: successor_proposed)
    end
  end
end
