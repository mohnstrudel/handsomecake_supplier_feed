module Stock
  # What the import knows about the stock of the shop's variants, from the
  # database alone: what the shop last stated, what the supplier's listing
  # says, what the stock rule wants and why (docs/SHOPIFY.md, "Stock"). No
  # request: the admin interface, bin/rails stock:status and the
  # reconciliation show it.
  class Status
    # last_written: the number the import last put on the variant, or took
    # over; nil where it did neither.
    Row = Data.define(:variant, :supplier, :decision, :last_written) do
      def managed? = variant.managed?
      def available = variant.shop_available
      # A maintenance run would write this variant's stock.
      def due? = !decision.nil? && decision.write?(available)
      # The shop did not answer the last write, and no reading settled it yet: nothing is written until then.
      def unanswered? = variant.stock_unanswered?
      # The supplier's listing is closed or gone, and the shop does not state
      # 0 for the variant (units on offer, or a number not known). At 0 the
      # product leaves the count by itself: no word takes it off any more.
      def listing_closed? = managed? && supplier.closed? && (available.nil? || available.positive?)
      # The shop states more than the import last wrote: a unit came back (a
      # cancelled order), or a person or another program raised it. A sale
      # behind such a number is not seen.
      def raised_elsewhere? = managed? && !variant.giving_back? && !available.nil? && !last_written.nil? && available > last_written
      # The listing is open, and which of its variants this one is was lost with the supplier's row: what the supplier has is not known, and the stock stays.
      def dropped? = managed? && !variant.giving_back? && supplier.unknown? && supplier.detail.include?(Supply::DROPPED)
      def sku = variant.sku || variant.shopify_variant_id
    end

    # The rows, one per variant of the shop the import knows, in the order of
    # the variants, with a fixed number of queries whatever their number.
    def self.rows(scope = ShopVariant.all, now: Time.current)
      variants = scope.includes(:prepared_variant).order(:id).to_a
      supply = Supply.new(now: now).for(variants.map(&:prepared_variant))
      managed = variants.select(&:managed?).map(&:id)
      ledger = ShopVariant.ledger(managed)
      written = StockEntry.where(shop_variant_id: managed).select("DISTINCT ON (shop_variant_id) shop_variant_id, quantity_after").order(:shop_variant_id, id: :desc).to_h { |entry| [ entry.shop_variant_id, entry.quantity_after ] }
      variants.map do |variant|
        supplier = supply.fetch(variant.prepared_variant_id)
        Row.new(variant: variant, supplier: supplier, decision: (variant.decision(supplier, **ledger.fetch(variant.id)) if variant.managed?), last_written: written[variant.id])
      end
    end

    # Of a scope of managed variants, those the stock rule may want fewer
    # units of than the shop last stated: a first choice by the database, so
    # that a page need not load every variant (#111). It may name too many,
    # never too few, and it decides nothing: the rule (Stock::Supply,
    # Stock::Policy) is asked about each of them (.rows). A stock is lowered
    # only where there is one, and where it is over the cap, a listing behind
    # the variant sold out, closed, is gone or states too few units for all
    # who draw from it (every one counted, active or not: at least as many as
    # the rule counts), a purchase of the variant counts, or it is being
    # given back. A new way to lower a stock belongs in here too:
    # spec/services/imports/automation/maintenance_check_spec.rb compares it
    # with the rule asked about every variant.
    def self.may_lower(scope)
      scope.where("shop_variants.shop_available > 0").where(<<~SQL.squish, cap: Policy::CAP)
        shop_variants.shop_available > :cap
        OR shop_variants.giving_back_since IS NOT NULL
        OR EXISTS (SELECT 1 FROM purchases WHERE purchases.shop_variant_id = shop_variants.id AND purchases.voided_at IS NULL)
        OR NOT EXISTS (SELECT 1 FROM prepared_variant_sources WHERE prepared_variant_sources.prepared_variant_id = shop_variants.prepared_variant_id AND prepared_variant_sources.role = 'base')
        OR EXISTS (SELECT 1 FROM prepared_variant_sources
                   JOIN product_variants ON product_variants.id = prepared_variant_sources.product_variant_id
                   JOIN products ON products.id = product_variants.product_id
                   WHERE prepared_variant_sources.prepared_variant_id = shop_variants.prepared_variant_id
                     AND (products.delisted_at IS NOT NULL OR products.availability IN ('discontinued', 'out_of_stock') OR product_variants.availability = 'out_of_stock'
                          OR COALESCE(product_variants.stock_quantity, products.stock_quantity) IS NOT NULL
                             AND COALESCE(product_variants.stock_quantity, products.stock_quantity) < shop_variants.shop_available
                             * (SELECT COUNT(*) FROM prepared_variant_sources drawing JOIN product_variants drawn ON drawn.id = drawing.product_variant_id
                                WHERE drawn.product_id = products.id)))
      SQL
    end

    # The numbers the admin interface shows: variants a maintenance run
    # would write, products whose listing is closed or gone and that are
    # still on offer, variants with more than the import last wrote, those
    # not paired with their open listing any more, and those whose last write
    # got no answer yet.
    def self.counts(rows = self.rows)
      managed = rows.select(&:managed?)
      {
        "variants" => rows.size, "managed" => managed.size, "not_at_target" => managed.count(&:due?),
        "not_read" => managed.count { |row| row.available.nil? },
        "listings_closed" => managed.select(&:listing_closed?).map { |row| row.variant.shop_product_id }.uniq.size,
        "raised_elsewhere" => managed.count(&:raised_elsewhere?),
        "dropped" => managed.count(&:dropped?),
        "unanswered" => managed.count(&:unanswered?)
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
