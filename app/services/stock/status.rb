module Stock
  # What the import knows about the stock of the shop's variants, from the
  # database alone: what the shop last stated, what the supplier's listing
  # says, what the stock rule wants and why (docs/SHOPIFY.md, "Stock"). No
  # request: the admin interface, bin/rails stock:status and the
  # reconciliation show it.
  class Status
    Row = Data.define(:variant, :supplier, :decision) do
      def managed? = variant.managed?
      def available = variant.shop_available
      # A maintenance run would write this variant's stock.
      def due? = !decision.nil? && decision.write?(available)
      # The supplier's listing is closed or gone, and the shop does not state
      # 0 for the variant (units on offer, or a number not known). At 0 the
      # product leaves the count by itself: no word takes it off any more.
      def listing_closed? = managed? && supplier.closed? && (available.nil? || available.positive?)
      def sku = variant.sku || variant.shopify_variant_id
    end

    # The rows, one per variant of the shop the import knows, in the order of
    # the variants, with a fixed number of queries whatever their number.
    def self.rows(scope = ShopVariant.all, now: Time.current)
      variants = scope.includes(:prepared_variant).order(:id).to_a
      supply = Supply.new(now: now).for(variants.map(&:prepared_variant))
      ledger = ShopVariant.ledger(variants.select(&:managed?).map(&:id))
      variants.map do |variant|
        supplier = supply.fetch(variant.prepared_variant_id)
        Row.new(variant: variant, supplier: supplier, decision: (variant.decision(supplier, **ledger.fetch(variant.id)) if variant.managed?))
      end
    end

    # The numbers the admin interface shows: variants a maintenance run
    # would write, products whose listing is closed or gone and that are
    # still on offer.
    def self.counts(rows = self.rows)
      managed = rows.select(&:managed?)
      {
        "variants" => rows.size, "managed" => managed.size, "not_at_target" => managed.count(&:due?),
        "not_read" => managed.count { |row| row.available.nil? },
        "listings_closed" => managed.select(&:listing_closed?).map { |row| row.variant.shop_product_id }.uniq.size
      }
    end

    # A row as a line of text.
    def self.line(row)
      variant = row.variant
      shop = row.available.nil? ? "shop ?" : "shop #{row.available} (#{variant.shop_available_at&.utc&.strftime('%Y-%m-%d %H:%M')}, #{variant.shop_read_via})"
      supplier = "supplier #{row.supplier.kind}#{" #{row.supplier.quantity}" unless row.supplier.quantity.nil?}"
      rule = if row.decision.nil? then "the shop's stock: not taken over"
      elsif row.due? then "WRITE #{row.available} -> #{row.decision.target} (#{row.decision.reason})"
      elsif row.decision.leaves? then "left as it is (#{row.decision.reason})"
      else "as the rule wants (#{row.decision.reason})"
      end
      offered = ("offered #{variant.offered}, bought #{variant.purchased}" if variant.managed?)
      [ row.sku.to_s.ljust(36), shop, offered, supplier, rule ].compact.join(" · ")
    end
  end
end
