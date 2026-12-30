module Stock
  module Storemate
    # The owner's free units per variant of the shop, for every variant of a
    # complete reading of the shop, those the import does not know included
    # (#51; docs/SHOPIFY.md, "The stock file"). Holdings hands it the
    # purchases of StoreMate and how units are counted
    # (Holdings#shop_units); it reads nothing itself.
    #
    # Where a person states the units at a take-over, the file for Shopify's
    # import takes the number as it is. So a variant whose units are not
    # sure has a doubt instead of a number:
    #
    #   units_unassigned    a purchase of the product, or with its SKU, whose
    #                       units may be free and whose variant is not sure
    #   warehouse_undecided a unit of it is in a warehouse nobody decided about
    #                       (a reading of the API; an upload is stopped as a
    #                       whole then)
    #   units_missing       a purchase of the variant StoreMate has no unit of,
    #                       or, for a reading of the API, fewer than were bought
    #   sales_not_known     it has free units, and the file of the units sold
    #                       and not linked yet was not uploaded
    #   sales_unassigned    it has free units, and units of the product were
    #                       sold without a variant, on one no purchase names, or
    #                       under another of StoreMate's products (SalesElsewhere)
    #   export_before       it has free units, and what StoreMate says is older
    #                       than the reading of the shop: a unit sold in
    #                       between would count twice
    #
    # A variant no purchase names has 0 free units: that is what StoreMate
    # says. What names no product of the shop at all is #unplaced, which a
    # person has to look at first.
    class ShopUnits
      DOUBTS = %i[units_unassigned warehouse_undecided units_missing sales_not_known sales_unassigned export_before].freeze

      Units = Data.define(:free, :doubt)
      # A purchase, or a row of the export that could not be read, that may be any product's. free: nil where that is not known.
      # partly: StoreMate has some of its units and not all of them, so there may be more than free says. Not part of what a person confirms.
      Unplaced = Data.define(:id, :title, :sku, :free, :line, :partly) do
        def initialize(partly: false, **) = super
        def read? = id.start_with?("purchase")
      end

      NONE = Units.new(free: 0, doubt: nil).freeze

      # variants: what answers product_id, variant_id and sku, of the whole shop. tally: Holdings' count of the units of some purchases.
      def initialize(upload:, purchases:, variants:, tally:, read_at:)
        @upload = upload
        @purchases = purchases
        @variants = variants
        @tally = tally
        @read_at = read_at
      end

      def of(variant_id) = units[variant_id] || NONE

      def unplaced
        @unplaced ||= nowhere.map { |purchase| Unplaced.new(id: "purchase #{purchase.storemate_purchase_id}", title: purchase.title, sku: purchase.sku, free: (free(purchase) unless purchase.units_count.zero?), line: purchase.line, partly: missing?(purchase) && purchase.units_count.positive?) } +
                      unreadable
      end

      private

      # The rows that did not read: all of them count, also those beyond the ones that are listed. Another upload has other lines.
      def unreadable
        lines = @upload.unreadable.map { |row| row["line"] }
        Array.new(@upload.unreadable_count) { |index| Unplaced.new(id: "upload #{@upload.id} row #{index + 1}", title: nil, sku: nil, free: nil, line: lines[index]) }
      end

      def units
        @units ||= begin
          placed.group_by { |_, id| id }.transform_values { |pairs| units_of(pairs.map(&:first), pairs.first.last) }.merge(doubtful.index_with { Units.new(free: nil, doubt: :units_unassigned) })
        end
      end

      def units_of(rows, id)
        counted = @tally.call(rows)
        return Units.new(free: nil, doubt: :warehouse_undecided) if @upload.api? && counted.undecided.positive?
        return Units.new(free: nil, doubt: :units_missing) if rows.any? { |row| missing?(row) }

        sold = rows.map { |row| [ row.storemate_product_id, row.storemate_variant_id ] }.uniq.sum { |product, variant| sold(product)[variant.to_s].to_i }
        free = [ counted.free - sold, 0 ].max
        doubt = doubt_of(rows, id) if free.positive?
        Units.new(free: (free unless doubt), doubt: doubt)
      end

      def doubt_of(rows, id)
        return :sales_not_known unless @upload.sales_given
        return :sales_unassigned if rows.map(&:storemate_product_id).uniq.any? { |product| sold(product).sum { |variant, count| storemate_variants.include?(variant) ? 0 : count }.positive? }

        variant = by_id.fetch(id)
        return :sales_unassigned if elsewhere.of(variant_id: id, product_id: variant.product_id, sku: variant.sku).any?

        :export_before if @read_at && (@upload.as_of.nil? || @upload.as_of < @read_at)
      end

      # --- which variant a purchase belongs to ---

      # [ [ purchase, the shop's ID of its variant ] ]
      def placed = @placed ||= @purchases.filter_map { |purchase| variant_of(purchase)&.then { |id| [ purchase, id ] } }
      def placed?(purchase) = (@placed_purchases ||= placed.to_set { |entry, _| entry.id }).include?(purchase.id)
      # Those that belong to no variant for sure and may have a free unit.
      def not_placed = @not_placed ||= @purchases.reject { |purchase| placed?(purchase) || !matters?(purchase) }
      # The variants such a purchase may mean, and the purchases that name nothing of the shop.
      def doubtful = not_placed.flat_map { |purchase| concerned(purchase) }.uniq
      def nowhere = @nowhere ||= not_placed.select { |purchase| concerned(purchase).empty? }

      def missing?(purchase) = purchase.units_missing? && (@upload.api? || purchase.units_count.zero?)
      def matters?(purchase) = missing?(purchase) || free(purchase).positive?
      # Units without a sale, those in a warehouse nobody decided about included.
      def free(purchase) = @tally.call([ purchase ]).then { |tally| tally.free + tally.undecided }

      # By the rules of Holdings, over every variant of the shop: the shop's
      # number, else a SKU one variant has on either side, never against the
      # product the row names, and never a deactivated variant or a title.
      def variant_of(purchase)
        return if purchase.deactivated || purchase.storemate_variant_id.nil?

        found = purchase.shopify_variant_id ? by_id[purchase.shopify_variant_id] : by_sku(purchase)
        found.variant_id if found && purchase.shopify_product_id.in?([ nil, found.product_id ])
      end

      def by_sku(purchase)
        sku = purchase.sku&.downcase or return
        found = with_sku.fetch(sku, [])
        return unless found.one? && storemate_with(:sku)[sku].one?

        found.first if (storemate_with(:shopify_variant_id).fetch(found.first.variant_id.downcase, []) - [ purchase.storemate_variant_id ]).empty?
      end

      def concerned(purchase)
        [ by_id[purchase.shopify_variant_id], *of_product.fetch(purchase.shopify_product_id, []), *with_sku.fetch(purchase.sku.to_s.downcase, []) ].compact.map(&:variant_id).uniq
      end

      def by_id = @by_id ||= @variants.index_by(&:variant_id)
      def of_product = @of_product ||= @variants.group_by(&:product_id)
      def with_sku = @with_sku ||= @variants.select { |variant| variant.sku.present? }.group_by { |variant| variant.sku.downcase }

      # { a SKU or a number of the shop => StoreMate's variants that have it }, over the whole export.
      def storemate_with(name)
        (@storemate_with ||= {})[name] ||= @purchases.select { |row| row.storemate_variant_id && row.public_send(name) }.group_by { |row| row.public_send(name).downcase }
                                                     .transform_values { |rows| rows.map(&:storemate_variant_id).uniq }
      end

      def storemate_variants = @storemate_variants ||= placed.to_set { |purchase, _| purchase.storemate_variant_id.to_s }
      # placed is by purchase: a sale names StoreMate's product and variant.
      def elsewhere = @elsewhere ||= SalesElsewhere.new(upload: @upload, purchases: @purchases, placed: placed.to_h { |purchase, id| [ [ purchase.storemate_product_id, purchase.storemate_variant_id ], id ] })
      def sold(product) = @upload.unlinked_sales.fetch(product.to_s, {})
    end
  end
end
