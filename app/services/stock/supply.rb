module Stock
  # What the supplier says about prepared variants, as far as their stock is
  # concerned: read from the listings behind them (prepared_variant_sources,
  # product_variants, products), from the database alone. Nothing here
  # fetches a page; Stock::SupplierCheck, a maintenance run and a run that
  # would create a product do that, through the synchronisation.
  #
  #   Stock::Supply.new.for(prepared.active_variants)   # => { variant ID => SupplierState }
  #
  # One listing:
  #
  # * gone (delisted after NOT_FOUND_THRESHOLD "not found" answers) or
  #   closed (availability "discontinued"): closed, which is not sold out;
  # * the last reading failed, it was never read, or not within
  #   STOCK_SUPPLIER_MAX_AGE_HOURS: unknown;
  # * the variant or the listing is out of stock, or the supplier states 0
  #   units: sold out;
  # * pre-order or in stock: it delivers, with the units the supplier
  #   states, where it states some;
  # * anything else: unknown.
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
  # A closed listing a person said is sold out (prepared_products
  # listing_sold_out_at) is sold out. The word is about that closing: once
  # the synchronisation saw a listing behind the product change its
  # availability or come back after it, the word is spent, and a later
  # closing keeps the stock again until a person says so again (owner,
  # 2026-12-10).
  class Supply
    # Which kind decides when the listings behind a variant disagree.
    PRECEDENCE = %i[sold_out closed unknown can_deliver].freeze
    DELIVERING = %w[preorder in_stock].freeze
    # The supplier's changes that end a closing (product_changes.change_type).
    REOPENING = %w[availability_change relisted].freeze

    # Whether the person's word that the product's listing is sold out no
    # longer holds: a listing behind the product changed its availability
    # or came back after it was said.
    def self.word_spent?(prepared)
      return false if prepared.listing_sold_out_at.nil?

      listings = PreparedVariantSource.joins(:product_variant).where(prepared_variant_id: prepared.variants.select(:id)).select("product_variants.product_id")
      ProductChange.where(product_id: listings, change_type: REOPENING).where("detected_at > ?", prepared.listing_sold_out_at).exists?
    end

    def initialize(now: Time.current, max_age: FeedSettings.stock_supplier_max_age_hours.hours)
      @now = now
      @max_age = max_age
    end

    def for(variants)
      variants = Array(variants)
      sources = PreparedVariantSource.where(prepared_variant_id: variants.map(&:id)).includes(product_variant: :product).to_a
      shares = sharing(sources)
      grouped = sources.group_by(&:prepared_variant_id)
      # A person's word about a closed listing, where it still holds.
      @said = PreparedProduct.where(id: variants.map(&:prepared_product_id)).where.not(listing_sold_out_at: nil)
                             .reject { |prepared| self.class.word_spent?(prepared) }
                             .to_h { |prepared| [ prepared.id, [ prepared.listing_sold_out_at, prepared.listing_sold_out_by ] ] }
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
      if kind == :closed && (at, by = @said[variant.prepared_product_id])
        return state(:sold_out, nil, read_at, "#{detail} #{by} said on #{at.to_date.iso8601} that it is sold out.", listings)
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
      return state(:closed, nil, read_at, "The listing is closed.", own) if product.availability == "discontinued"
      return state(:unknown, nil, read_at, "The last reading of the listing failed.", own) if product.last_error.present?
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

    def state(kind, quantity, read_at, detail, listings = [], stale = [])
      SupplierState.new(kind: kind, quantity: quantity, read_at: read_at, detail: detail, listings: listings, stale: stale)
    end
  end
end
