module Stock
  module Storemate
    # What the owner has according to StoreMate, unit by unit: the one reader
    # of the rows of an uploaded export or a reading of the API, for the page
    # "Purchases", "Take the stock over" and the stock files (docs/SHOPIFY.md,
    # "StoreMate's export" and "StoreMate over its API"). From the database
    # alone, and it writes nothing.
    #
    # A unit is free where no sale is linked to it and its warehouse counts
    # (owner, 2026-12-22). Whether a warehouse counts is a person's saved
    # decision (StoremateWarehouse); without one its units are not counted.
    #
    # An upload with a warehouse nobody decided about proposes nothing at all.
    # For a reading of the API (#21), which comes every hour and may bring a
    # new warehouse, only the variants with a unit in it are held up, and a
    # variant whose number is not sure has a doubt (DOUBTS) and no proposal.
    #
    # Which variant of the shop a purchase belongs to is worked out here and
    # not stored, so that a product linked after the upload is found.
    class Holdings
      # Why a purchase has no variant of the shop, in words.
      REASONS = {
        deactivated: "the variant is deactivated in StoreMate",
        no_variant: "no variant in StoreMate",
        no_sku: "neither the shop's number nor a SKU",
        sku_unknown: "no variant the import knows has the SKU",
        sku_twice_in_export: "two of StoreMate's variants have the SKU",
        sku_twice_in_shop: "two variants the import knows have the SKU",
        sku_other_product: "StoreMate names another product of the shop than the one whose variant has the SKU",
        sku_taken: "another of StoreMate's variants names the shop's variant with this SKU"
      }.freeze

      # Why a reading of the API proposes nothing for a variant, the first
      # that applies:
      #
      #   old               the reading is older than a day, or StoreMate does
      #                     not say until when it knows the sales
      #   undecided         a unit of it is in a warehouse nobody decided about
      #   units_missing     StoreMate has fewer units than were bought
      #   units_unassigned  a purchase names the product or the SKU, may have a
      #                     free unit, and its variant cannot be told
      #   sales_unassigned  it has free units, and units of the product were
      #                     sold without a variant or on another one
      DOUBTS = %i[old undecided units_missing units_unassigned sales_unassigned].freeze

      # What a reading states of a variant, for the count of its own units
      # (Counts): free_now, below 0 where more was sold than is there; the
      # units in a warehouse nobody decided about; and every doubt but `old`,
      # which says nothing of the units.
      Stated = Data.define(:free, :undecided, :doubts)

      # What StoreMate says about one variant of the shop: every purchase
      # that names it, whatever its date.
      #
      # units: the units of its purchases. free, linked (of them closed: the
      # sale is cancelled or refunded), left_out ({ warehouse => units }
      # without a sale where it does not count), undecided: units without a
      # sale in a warehouse nobody decided about. unlinked_sales: units sold
      # and not linked yet, nil where no sales file was uploaded.
      # sold_without_variant, sold_elsewhere: such units of the same product
      # without a variant, or of a variant without a purchase of a variant
      # of the shop; shown, never subtracted. without_units:
      # its purchases StoreMate has no unit of. decided: whether every
      # warehouse has a decision, for an upload of all of it, for a reading of
      # the units of this variant. doubt: one of DOUBTS, nil for an upload.
      # doubts: all of them but `old`.
      Holding = Data.define(:shop_variant, :title, :variant_title, :by_sku, :units, :free, :linked, :closed, :left_out, :undecided,
                            :unlinked_sales, :sold_without_variant, :sold_elsewhere, :without_units, :decided, :doubt, :doubts) do
        # Free and promised to nobody. Below 0: more was sold than is there.
        def free_now = free - unlinked_sales.to_i

        # The owner's own units to state at a take-over. None while a
        # warehouse has no decision, and none where StoreMate has no unit
        # of any of the purchases: the file cannot say what is left of them.
        # None where the number is in doubt.
        def proposal = ([ free_now, 0 ].max if decided && units.positive? && doubt.nil?)
        def owed = [ -free_now, 0 ].max

        def sku = shop_variant.sku || shop_variant.shopify_variant_id
        # The shop had the product, and its stock is still the shop's.
        def take_over? = shop_variant.shop_product.existing? && !shop_variant.managed?

        # For a variant the import keeps, as the stock rule counts it.
        def counted = shop_variant.purchased
        def sold_in_shop = ([ shop_variant.offered - shop_variant.shop_available, 0 ].max if shop_variant.managed? && shop_variant.shop_available)
        def own = (counted - sold_in_shop if sold_in_shop)
      end

      # A product of the shop with purchases of variants the import does not
      # know. shop_product: the link, where the product is linked and only
      # the variant is not paired.
      Unlinked = Data.define(:shopify_product_id, :title, :variants, :units, :free, :left_out, :shop_product)
      # number: StoreMate's, nil for an upload. before: the name it had when
      # it was decided about.
      Warehouse = Data.define(:number, :name, :units, :without_sale, :counts, :before) do
        def initialize(number: nil, before: nil, **) = super
        def decided? = !counts.nil?
        def renamed? = !before.nil? && before != name
      end
      Unmatched = Data.define(:purchase, :reason)
      Totals = Data.define(:purchases, :units, :free, :linked, :left_out, :undecided)

      LISTS = %w[proposed kept not_linked no_variant no_units unreadable].freeze
      # A reading has no row that does not read. Listed instead: units sold of
      # a product that is there, without a variant or on another one.
      API_LISTS = [ *LISTS.without("unreadable"), "sold_unplaced" ].freeze

      attr_reader :upload

      # Of what is in force, the upload in use or the kept reading, or nil.
      def self.current = StoremateUpload.in_force&.then { |upload| new(upload) }

      def initialize(upload)
        @upload = upload
      end

      # What StoreMate says about the variant, or nil where no purchase names it.
      def for(shop_variant) = holdings[shop_variant.id]

      # Whether StoreMate names the product, or for a reading the SKU, of the
      # variant with a purchase whose variant cannot be told: "none bought"
      # would be a guess.
      def not_told?(shop_variant)
        return true if named_products.include?(shop_variant.shop_product.shopify_product_id)

        upload.api? && concerned?(shop_variant)
      end

      # What the count of the own units takes, for every variant of the shop,
      # also one no purchase names: it has no unit then. Units sold under
      # another entry of StoreMate's by the variant's own number are taken off
      # here; a proposal gives no number then (sales_unassigned).
      def stated(shop_variant)
        found = self.for(shop_variant)
        # Sold under another entry of StoreMate's that names this very variant: none of it is in the holding's own sales (SalesElsewhere).
        owed = elsewhere_of(shop_variant).select { |entry| entry["shopify_variant_id"] == shop_variant.shopify_variant_id }.sum { |entry| units_sold(entry) }
        return Stated.new(free: found.free_now - owed, undecided: found.undecided, doubts: found.doubts) if found

        Stated.new(free: -owed, undecided: 0, doubts: not_told?(shop_variant) ? %i[units_unassigned] : [])
      end

      # Whether anything of it is counted: an upload only once every warehouse has a decision.
      def counted? = upload.api? || decided?
      def lists = upload.api? ? API_LISTS : LISTS

      # The lists of the page. Every purchase of an upload that was read counts
      # in exactly one: without a unit in no_units, else where its variant of
      # the shop belongs. In a reading one that lacks some of its units is in
      # both.
      def list(name)
        case name
        when "proposed" then proposed
        when "kept" then kept
        when "not_linked" then not_linked
        when "no_variant" then no_variant
        when "no_units" then no_units
        when "unreadable" then upload.unreadable
        when "sold_unplaced" then sold_unplaced
        else raise ArgumentError, "No list is named #{name.inspect}."
        end
      end

      # { list => how many entries it has }
      def counts = lists.index_with { |name| name == "unreadable" ? upload.unreadable_count : list(name).size }

      def totals
        @totals ||= Totals.new(purchases: purchases.size, units: purchases.sum(&:units_count), left_out: tally(purchases).left_out.values.sum,
                               **tally(purchases).to_h.slice(:free, :linked, :undecided))
      end

      # The warehouses the upload names, by their units.
      def figures = @figures ||= Figures.new(upload)
      delegate :warehouses, :undecided_warehouses, :decided?, to: :figures

      # The units sold and not linked yet: how many, and of how many products.
      def unlinked_sales = [ upload.unlinked_sales.values.sum { |variants| variants.values.sum }, upload.unlinked_sales.size ]

      # The free units of every variant of a complete reading of the shop, each
      # with a doubt where they are not sure (#51; ShopUnits). read_at: when
      # the shop was read.
      def shop_units(variants, read_at:) = ShopUnits.new(upload: upload, purchases: purchases, variants: variants, tally: method(:tally), read_at: read_at)

      # Whether its purchases are not all there: a newer one took its place meanwhile.
      def incomplete? = purchases.size != upload.purchases_count

      # What a confirmation page was shown with: the upload and the decisions
      # about its warehouses.
      def basis = Digest::SHA256.hexdigest(JSON.generate([ upload.id, warehouses.map { |warehouse| [ warehouse.name, warehouse.counts ] }.sort_by(&:first) ]))

      private

      Tally = Data.define(:free, :linked, :closed, :left_out, :undecided)
      private_constant :Tally

      def purchases = @purchases ||= upload.purchases.to_a
      def decisions = @decisions ||= WarehouseDecisions.new(upload)

      # Every unit once: with a sale, or without one where its warehouse
      # counts, does not count, or has no decision.
      def tally(rows)
        free = linked = closed = undecided = 0
        left_out = Hash.new(0)
        rows.each do |row|
          row.units.each do |entry|
            count = entry["count"]
            if entry["linked"]
              linked += count
              closed += count if entry["closed"]
            else
              case decisions.counts(entry["warehouse_id"], entry["warehouse"])
              when true then free += count
              when false then left_out[entry["warehouse"]] += count
              else undecided += count
              end
            end
          end
        end
        Tally.new(free: free, linked: linked, closed: closed, left_out: left_out.to_h, undecided: undecided)
      end

      # --- which variant of the shop ------------------------------------------------

      Match = Data.define(:shop_variant, :reason, :by_sku) do
        def initialize(shop_variant: nil, reason: nil, by_sku: false) = super
      end
      private_constant :Match

      # { purchase => Match }: a variant of the shop, or why there is none.
      def matches = @matches ||= purchases.index_with { |purchase| match(purchase) }

      # In this order, the first that applies. A title never matches.
      def match(purchase)
        return Match.new(reason: :deactivated) if purchase.deactivated
        return Match.new(reason: :no_variant) if purchase.storemate_variant_id.nil?

        if purchase.shopify_variant_id
          found = by_id[purchase.shopify_variant_id]
          return found ? Match.new(shop_variant: found) : Match.new(reason: :not_linked)
        end

        by_sku(purchase)
      end

      # Only where the SKU says one variant on either side, of the product of
      # the shop the row names, where it names one, and no purchase names the
      # shop's variant by its number for another one of StoreMate's.
      def by_sku(purchase)
        sku = purchase.sku&.downcase or return Match.new(reason: :no_sku)
        return Match.new(reason: :sku_twice_in_export) if variants_with_sku[sku].many?

        found = shop_variants_with_sku[sku]
        return Match.new(reason: found.nil? ? :sku_unknown : :sku_twice_in_shop) unless found&.one?
        return Match.new(reason: :sku_other_product) unless purchase.shopify_product_id.in?([ nil, found.first.shop_product.shopify_product_id ])
        return Match.new(reason: :sku_taken) if (variants_with_id[found.first.shopify_variant_id].to_a - [ purchase.storemate_variant_id ]).any?

        Match.new(shop_variant: found.first, by_sku: true)
      end

      def shop_variants = ShopVariant.includes(shop_product: { prepared_product: :sources })
      def by_id = @by_id ||= shop_variants.where(shopify_variant_id: purchases.filter_map(&:shopify_variant_id).uniq).index_by(&:shopify_variant_id)

      def shop_variants_with_sku
        @shop_variants_with_sku ||= shop_variants.where("lower(shop_variants.sku) IN (?)", purchases.filter_map { |row| row.sku&.downcase if row.shopify_variant_id.nil? }.uniq).group_by { |variant| variant.sku.downcase }
      end

      # { SKU => StoreMate's variants that have it }, over the whole file.
      def variants_with_sku = @variants_with_sku ||= variants_by { |row| row.sku&.downcase }
      def variants_with_id = @variants_with_id ||= variants_by(&:shopify_variant_id)

      def variants_by(&key)
        purchases.select(&:storemate_variant_id).group_by(&key).transform_values { |rows| rows.map(&:storemate_variant_id).uniq }
      end

      # --- per variant ----------------------------------------------------------------

      # { shop_variants.id => Holding }
      def holdings
        @holdings ||= purchases.select { |purchase| matches[purchase].shop_variant }.group_by { |purchase| matches[purchase].shop_variant.id }.transform_values { |rows| holding(rows) }
      end

      def holding(rows)
        latest = rows.max_by(&:purchased_on)
        products = rows.map(&:storemate_product_id).uniq
        tally = tally(rows)
        found = Holding.new(
          shop_variant: matches[latest].shop_variant, title: latest.title, variant_title: latest.variant_title, by_sku: rows.any? { |row| matches[row].by_sku },
          units: rows.sum(&:units_count), without_units: rows.count { |row| row.units_count.zero? },
          decided: upload.api? ? tally.undecided.zero? : decided?, doubt: nil, doubts: [],
          unlinked_sales: (rows.map { |row| [ row.storemate_product_id, row.storemate_variant_id ] }.uniq.sum { |product, variant| sold(product)[variant.to_s].to_i } if upload.sales_given),
          sold_without_variant: products.sum { |product| sold(product)[UnlinkedSales::NO_VARIANT].to_i },
          sold_elsewhere: products.sum { |product| sold(product).except(UnlinkedSales::NO_VARIANT).sum { |variant, count| matched_variants.include?(variant) ? 0 : count } },
          **tally.to_h
        )
        return found unless upload.api?

        doubts = doubts(found, rows)
        found.with(doubts: doubts, doubt: upload.old? ? :old : doubts.first)
      end

      def doubts(found, rows)
        [
          (:undecided unless found.decided),
          (:units_missing if rows.any?(&:units_missing?)),
          (:units_unassigned if concerned?(found.shop_variant)),
          (:sales_unassigned if (found.free_now + found.undecided).positive? && ((found.sold_without_variant + found.sold_elsewhere).positive? || elsewhere_of(found.shop_variant).any?))
        ].compact
      end

      # The purchases whose variant cannot be told and that may have a free
      # unit: a unit without a sale, one nobody decided about included, or one
      # StoreMate has not entered (ShopUnits says the same for the stock file).
      def concerned?(shop_variant)
        @concerned ||= purchases.select { |purchase| REASONS.key?(matches[purchase].reason) && (purchase.units_missing? || tally([ purchase ]).then { |tally| tally.free + tally.undecided }.positive?) }
                                .then { |found| [ found.filter_map(&:shopify_product_id).to_set, found.filter_map { |purchase| purchase.sku&.downcase }.to_set ] }
        products, skus = @concerned
        products.include?(shop_variant.shop_product.shopify_product_id) || skus.include?(shop_variant.sku.to_s.downcase)
      end

      # The products of the shop StoreMate names with a unit of a variant that cannot be told or that the import does not know.
      def named_products = @named_products ||= (list("no_variant").map { |entry| entry.purchase.shopify_product_id } + list("not_linked").map(&:shopify_product_id)).compact.to_set

      def sold(product) = upload.unlinked_sales.fetch(product.to_s, {})
      # Of an entry of StoremateUpload#unlinked_sales_titles.
      def units_sold(entry) = sold(entry["product"])[entry["variant"]&.to_s || UnlinkedSales::NO_VARIANT].to_i
      # Sales under another product or variant of StoreMate's that may be of this one.
      def elsewhere_of(variant) = elsewhere.of(variant_id: variant.shopify_variant_id, product_id: variant.shop_product.shopify_product_id, sku: variant.sku)
      def elsewhere
        @elsewhere ||= SalesElsewhere.new(upload: upload, purchases: purchases, placed: purchases.filter_map { |purchase|
          matches[purchase].shop_variant&.then { |variant| [ [ purchase.storemate_product_id, purchase.storemate_variant_id ], variant.shopify_variant_id ] }
        }.to_h)
      end
      # StoreMate's variants whose sales some holding subtracts.
      def matched_variants = @matched_variants ||= purchases.select { |purchase| matches[purchase].shop_variant }.to_set { |purchase| purchase.storemate_variant_id.to_s }

      # --- the lists --------------------------------------------------------------------

      # What keeps the variants of its product from a proposal (sales_unassigned), as StoreMate names it.
      def sold_unplaced
        @sold_unplaced ||= begin
          products = purchases.select { |purchase| matches[purchase].shop_variant }.to_set(&:storemate_product_id)
          found = holdings.values.flat_map { |holding| elsewhere_of(holding.shop_variant) }.to_set
          upload.unlinked_sales_titles.select { |entry| found.include?(entry) || (products.include?(entry["product"]) && !matched_variants.include?(entry["variant"].to_s)) }
                .map { |entry| entry.merge("units" => units_sold(entry)) }.sort_by { |entry| [ entry["title"].to_s.downcase, entry["variant"].to_i ] }
        end
      end

      def with_units = @with_units ||= holdings.values.select { |holding| holding.units.positive? }.sort_by { |holding| [ -holding.free_now, holding.title.to_s, holding.sku ] }
      def proposed = with_units.select(&:take_over?)
      def kept = with_units.reject(&:take_over?)
      # For a reading also those with fewer units than were bought: they hold their variant up.
      def no_units = @no_units ||= purchases.select { |purchase| purchase.units_count.zero? || (upload.api? && purchase.units_missing?) }

      def no_variant
        @no_variant ||= purchases.filter_map do |purchase|
          reason = matches[purchase].reason
          Unmatched.new(purchase: purchase, reason: reason) if purchase.units_count.positive? && REASONS.key?(reason)
        end
      end

      def not_linked
        @not_linked ||= begin
          rows = purchases.select { |purchase| purchase.units_count.positive? && matches[purchase].reason == :not_linked }
          links = ShopProduct.includes(prepared_product: :sources).where(shopify_product_id: rows.filter_map(&:shopify_product_id).uniq).index_by(&:shopify_product_id)
          groups = rows.group_by { |row| row.shopify_product_id || row.storemate_product_id }.values.map do |of_product|
            counted = tally(of_product)
            Unlinked.new(shopify_product_id: of_product.last.shopify_product_id, title: of_product.last.title, variants: of_product.map(&:storemate_variant_id).uniq.size,
                         units: of_product.sum(&:units_count), free: counted.free, left_out: counted.left_out.values.sum, shop_product: links[of_product.last.shopify_product_id])
          end
          groups.sort_by { |group| [ -group.free, group.title.to_s ] }
        end
      end
    end
  end
end
