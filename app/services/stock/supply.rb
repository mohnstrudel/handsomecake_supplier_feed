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
  # The supplier can take a variant out of a listing; its row goes, and with
  # it the base of the prepared variant, whether add-ons are left or not. Such a variant follows the
  # product's primary listing where that is closed or gone (#51): nothing
  # there delivers it any more. While the listing is open, or its last
  # reading failed, what the supplier has of the variant is unknown, and the
  # detail says why (DROPPED). A row that comes back is a new one: the pair is
  # made again (OlderProducts::PairAgain), here nothing guesses it.
  #
  # A variant that stayed with an earlier listing when its product followed a
  # successor listing (Imports::Successors::Join) follows that earlier
  # listing, never the new primary one (.listings_of; #170): nobody would
  # ever pair it there, and its units would stay on offer for good.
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
  # matches, it is the same figure"); and where code can pair no variant of
  # the two (#170), only with such a photo or the same title. One that does not hold leaves the rule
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

    DROPPED = "The variant is not paired with the supplier's listing any more.".freeze

    # What is read of a listing behind a variant: these columns and no whole
    # rows, since a page asks about every variant at once and a listing's row
    # is long (description, raw data).
    Source = Data.define(:prepared_variant_id, :variant_id, :variant_availability, :variant_quantity, :product_id, :availability, :quantity, :read_at, :last_error, :delisted_at, :role)
    COLUMNS = %w[
      prepared_variant_sources.prepared_variant_id product_variants.id product_variants.availability product_variants.stock_quantity
      products.id products.availability products.stock_quantity products.last_scraped_at products.last_error products.delisted_at prepared_variant_sources.role
    ].freeze

    # { prepared variant's ID => the ID of the listing it follows without a pair }
    # of variants given as [ ID, prepared product's ID, variant_key ].
    def self.listings_of(rows)
      return {} if rows.empty?

      primary = PreparedProductSource.where(role: "primary", prepared_product_id: rows.map(&:second).uniq).pluck(:prepared_product_id, :product_id).to_h
      rows.to_h { |id, product, key| [ id, Imports::Successors::Join.listing_of(key) || primary[product] ] }.compact
    end

    def initialize(now: Time.current, max_age: FeedSettings.stock_supplier_max_age_hours.hours)
      @now = now
      @max_age = max_age
    end

    def for(variants)
      variants = Array(variants)
      sources = PreparedVariantSource.where(prepared_variant_id: variants.map(&:id)).joins(product_variant: :product).order(:id).pluck(*COLUMNS).map { |values| Source.new(*values) }
      shares = sharing(sources)
      grouped = sources.group_by(&:prepared_variant_id)
      grouped.default = []
      followed = followed_listings(variants.reject { |variant| grouped[variant.id].any? { |source| source.role == "base" } })
      proposals = SuccessorCandidate.open.where(prepared_product_id: variants.map(&:prepared_product_id).uniq).select(:id, :prepared_product_id, :basis, :evidence).to_a
      @proposed = proposals.select(&:holds_stock?).to_set(&:prepared_product_id)
      @not_holding = proposals.reject { |row| @proposed.include?(row.prepared_product_id) }.to_h { |row| [ row.prepared_product_id, row.pre_order? ? "neither the title nor a photo" : "no photo" ] }
      variants.to_h { |variant| [ variant.id, combine(variant, grouped[variant.id] + followed.fetch(variant.id, []), shares) ] }
    end

    def of(variant) = self.for([ variant ]).fetch(variant.id)

    private

    # { variant ID => [ the listing it follows, without a variant ] } of variants whose base the listing no longer has.
    def followed_listings(variants)
      listings = self.class.listings_of(variants.map { |variant| [ variant.id, variant.prepared_product_id, variant.variant_key ] })
      return {} if listings.empty?

      read = Product.where(id: listings.values.uniq).pluck(*COLUMNS[4..-2]).index_by(&:first)
      listings.transform_values { |listing| read[listing] }.compact.to_h { |variant, row| [ variant, [ Source.new(variant, nil, nil, nil, *row, "base") ] ] }
    end

    def combine(variant, sources, shares)
      return state(:unknown, nil, nil, "No listing of the supplier is behind the variant.") if sources.empty?

      states = sources.map { |source| listing(source, shares) }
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
      if PROPOSABLE.include?(kind) && (nothing = @not_holding[variant.prepared_product_id])
        detail = "#{detail} A successor listing is proposed, but #{nothing} of the two agrees: the stock follows the rule."
      end

      # Only where nothing but the age of readings leaves it unknown does a reading decide it.
      stale = kind == :unknown && deciding.all? { |found| found.stale.any? } ? listings : []
      state(kind, quantity, read_at, detail, listings, stale)
    end

    def listing(source, shares)
      read_at = source.read_at
      own = [ source.product_id ]
      if source.delisted_at
        return state(:closed, nil, read_at, "The listing is gone (since #{source.delisted_at.to_date.iso8601}).", own)
      end
      return state(:unknown, nil, read_at, "The last reading of the listing failed.", own) if source.last_error.present?
      return state(:closed, nil, read_at, "The listing is closed.", own) if source.availability == "discontinued"
      return state(:unknown, nil, read_at, DROPPED, own) if source.variant_id.nil?
      return state(:unknown, nil, nil, "The listing was never read.", own) if read_at.nil?
      return state(:unknown, nil, read_at, "The listing was last read on #{read_at.utc.iso8601}.", own, own) if read_at < @now - @max_age

      stated, pool = stated(source)
      if source.variant_availability == "out_of_stock" || source.availability == "out_of_stock" || stated&.zero?
        return state(:sold_out, nil, read_at, "The supplier sold out.", own)
      end
      unless DELIVERING.include?(source.availability)
        return state(:unknown, nil, read_at, "The listing says nothing usable about its availability (#{source.availability}).", own)
      end

      share = stated && stated / shares.fetch(pool, 1)
      words = stated.nil? ? "states no number" : "states #{stated}#{" for #{shares.fetch(pool, 1)} variants" if shares.fetch(pool, 1) > 1}"
      state(:can_deliver, share, read_at, "The supplier delivers (#{source.availability.tr('_', ' ')}) and #{words}.", own)
    end

    # The units the supplier states, and what they are stated for.
    def stated(source)
      return [ source.variant_quantity, [ :variant, source.variant_id ] ] unless source.variant_quantity.nil?
      return [ source.quantity, [ :product, source.product_id ] ] unless source.quantity.nil?

      [ nil, nil ]
    end

    # How many active prepared variants draw from each stated number.
    def sharing(sources)
      products = sources.map(&:product_id).uniq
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
