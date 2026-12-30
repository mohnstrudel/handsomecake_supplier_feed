module Stock
  module Storemate
    # What the owner has according to an uploaded export, unit by unit: the
    # one reader of its rows, for the page "Purchases" and for "Take the
    # stock over" (docs/SHOPIFY.md, "StoreMate's export"). From the database
    # alone, and it writes nothing.
    #
    # A unit is free where no sale is linked to it and its warehouse counts
    # (owner, 2026-12-22). Whether a warehouse counts is a person's saved
    # decision per name (StoremateWarehouse); without one its units are not
    # counted.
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
        sku_other_product: "the export names another product of the shop than the one whose variant has the SKU",
        sku_taken: "another of StoreMate's variants names the shop's variant with this SKU"
      }.freeze

      # What the export says about one variant of the shop: every purchase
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
      # warehouse of the upload has a decision.
      Holding = Data.define(:shop_variant, :title, :variant_title, :by_sku, :units, :free, :linked, :closed, :left_out, :undecided,
                            :unlinked_sales, :sold_without_variant, :sold_elsewhere, :without_units, :decided) do
        # Free and promised to nobody. Below 0: more was sold than is there.
        def free_now = free - unlinked_sales.to_i

        # The owner's own units to state at a take-over. None while a
        # warehouse has no decision, and none where StoreMate has no unit
        # of any of the purchases: the file cannot say what is left of them.
        def proposal = ([ free_now, 0 ].max if decided && units.positive?)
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
      Warehouse = Data.define(:name, :units, :without_sale, :counts) do
        def decided? = !counts.nil?
      end
      Unmatched = Data.define(:purchase, :reason)
      Totals = Data.define(:purchases, :units, :free, :linked, :left_out, :undecided)

      LISTS = %w[proposed kept not_linked no_variant no_units unreadable].freeze

      attr_reader :upload

      # Of the upload a person confirmed, or nil.
      def self.current = StoremateUpload.current&.then { |upload| new(upload) }

      def initialize(upload)
        @upload = upload
      end

      # What the export says about the variant, or nil where no purchase names it.
      def for(shop_variant) = holdings[shop_variant.id]

      # The lists of the page. Every purchase that was read counts in exactly
      # one: without a unit in no_units, else where its variant of the shop
      # belongs.
      def list(name)
        case name
        when "proposed" then proposed
        when "kept" then kept
        when "not_linked" then not_linked
        when "no_variant" then no_variant
        when "no_units" then no_units
        when "unreadable" then upload.unreadable
        else raise ArgumentError, "No list is named #{name.inspect}."
        end
      end

      # { list => how many entries it has }
      def counts = LISTS.index_with { |name| name == "unreadable" ? upload.unreadable_count : list(name).size }

      def totals
        @totals ||= Totals.new(purchases: purchases.size, units: purchases.sum(&:units_count), left_out: tally(purchases).left_out.values.sum,
                               **tally(purchases).to_h.slice(:free, :linked, :undecided))
      end

      # The warehouses the upload names, by their units.
      def warehouses
        @warehouses ||= purchases.flat_map(&:units).group_by { |entry| entry["warehouse"] }.map do |name, entries|
          Warehouse.new(name: name, units: entries.sum { |entry| entry["count"] }, without_sale: entries.sum { |entry| entry["linked"] ? 0 : entry["count"] }, counts: decisions[name])
        end.sort_by { |warehouse| [ -warehouse.units, warehouse.name ] }
      end

      def undecided_warehouses = warehouses.reject(&:decided?)
      def decided? = undecided_warehouses.empty?

      # The units sold and not linked yet: how many, and of how many products.
      def unlinked_sales = [ upload.unlinked_sales.values.sum { |variants| variants.values.sum }, upload.unlinked_sales.size ]

      # The free units of every variant of a complete reading of the shop, each
      # with a doubt where they are not sure (#51; ShopUnits). read_at: when
      # the shop was read.
      def shop_units(variants, read_at:) = ShopUnits.new(upload: upload, purchases: purchases, variants: variants, tally: method(:tally), read_at: read_at)

      # Whether the export's purchases are not all there: a newer export took its place meanwhile.
      def incomplete? = purchases.size != upload.purchases_count

      # What a confirmation page was shown with: the upload and the decisions
      # about its warehouses.
      def basis = Digest::SHA256.hexdigest(JSON.generate([ upload.id, warehouses.map { |warehouse| [ warehouse.name, warehouse.counts ] }.sort_by(&:first) ]))

      private

      Tally = Data.define(:free, :linked, :closed, :left_out, :undecided)
      private_constant :Tally

      def purchases = @purchases ||= upload.purchases.to_a
      def decisions = @decisions ||= StoremateWarehouse.decisions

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
              case decisions[entry["warehouse"]]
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
        # A purchase without a unit has no date where StoreMate's API said it (#21).
        latest = rows.max_by { |row| row.purchased_on&.jd.to_i }
        products = rows.map(&:storemate_product_id).uniq
        Holding.new(
          shop_variant: matches[latest].shop_variant, title: latest.title, variant_title: latest.variant_title, by_sku: rows.any? { |row| matches[row].by_sku },
          units: rows.sum(&:units_count), without_units: rows.count { |row| row.units_count.zero? }, decided: decided?,
          unlinked_sales: (rows.map { |row| [ row.storemate_product_id, row.storemate_variant_id ] }.uniq.sum { |product, variant| sold(product)[variant.to_s].to_i } if upload.sales_given),
          sold_without_variant: products.sum { |product| sold(product)[UnlinkedSales::NO_VARIANT].to_i },
          sold_elsewhere: products.sum { |product| sold(product).except(UnlinkedSales::NO_VARIANT).sum { |variant, count| matched_variants.include?(variant) ? 0 : count } },
          **tally(rows).to_h
        )
      end

      def sold(product) = upload.unlinked_sales.fetch(product.to_s, {})
      # StoreMate's variants whose sales some holding subtracts.
      def matched_variants = @matched_variants ||= purchases.select { |purchase| matches[purchase].shop_variant }.to_set { |purchase| purchase.storemate_variant_id.to_s }

      # --- the lists --------------------------------------------------------------------

      def with_units = @with_units ||= holdings.values.select { |holding| holding.units.positive? }.sort_by { |holding| [ -holding.free_now, holding.title.to_s, holding.sku ] }
      def proposed = with_units.select(&:take_over?)
      def kept = with_units.reject(&:take_over?)
      def no_units = @no_units ||= purchases.select { |purchase| purchase.units_count.zero? }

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
