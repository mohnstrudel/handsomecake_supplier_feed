module Imports
  # Whose goods lie in stock at the supplier now, as its listing was last
  # read successfully, and since when (#168; docs/SHOPIFY.md, "Released in
  # China"). From the database alone, for many products in a fixed number of
  # queries:
  #
  #   Imports::GoodsArrived.of([ prepared.id ])   # => { prepared product ID => Arrival }
  #
  # A product is among them where its primary listing is in stock. A listing
  # whose last reading failed, that is closed, gone or was never read says
  # nothing. The shop has one warehouse location for the whole product, so
  # nothing is said either where the supplier offers a part of it as a
  # pre-order: a title that says pre-order, or a version or an add-on behind
  # one of the product's variants that is one, by its listing or by the words
  # of its option. An active variant counts, and so does one that is excluded
  # or withdrawn while the shop has it (a shop_variants row). One that stayed
  # with an earlier listing when the product followed a new one (#170) counts
  # only while that listing is offered: once it is closed, gone or sold out,
  # the supplier offers nothing of it, also not as a pre-order. How old the reading is plays no part.
  class GoodsArrived
    # since: when the feed last recorded that the listing became in stock,
    # nil where it knows it in stock only.
    Arrival = Data.define(:since) do
      # Whether something happened after the goods arrived.
      def after?(time) = time.present? && (since.nil? || time >= since)
    end
    IN_STOCK = "in_stock".freeze
    PREORDER = "preorder".freeze

    def self.of(ids) = new(ids).call

    def initialize(ids)
      @ids = Array(ids)
    end

    def call
      listings = in_stock
      partly = partly_preorder(listings.keys)
      listings = listings.except(*partly)
      since = arrived_at(listings.values)
      listings.transform_values { |listing| Arrival.new(since: since[listing]) }
    end

    private

    # { prepared product ID => its primary listing's ID }
    def in_stock
      return {} if @ids.empty?

      PreparedProductSource.where(prepared_product_id: @ids, role: "primary").joins(:product)
                           .where(products: { availability: IN_STOCK, delisted_at: nil }).where.not(products: { last_scraped_at: nil })
                           .pluck(:prepared_product_id, :product_id, "products.original_title", "products.last_error")
                           .reject { |_, _, title, error| error.present? || title.to_s.match?(WarehouseLocation::PREORDER_TITLE) }
                           .to_h { |id, listing, _, _| [ id, listing ] }
    end

    IN_SHOP = "prepared_variants.status = 'active' OR EXISTS (SELECT 1 FROM shop_variants WHERE shop_variants.prepared_variant_id = prepared_variants.id)".freeze
    # A base's listing that offers nothing is none of the primary one's, which is in stock.
    OFFERED = "prepared_variant_sources.role <> 'base' OR (products.delisted_at IS NULL AND products.availability NOT IN (?))".freeze
    private_constant :IN_SHOP, :OFFERED

    def partly_preorder(ids)
      return [] if ids.empty?

      PreparedVariantSource.joins(:prepared_variant, product_variant: :product).where(prepared_variants: { prepared_product_id: ids }).where(IN_SHOP).where(OFFERED, Successors::Rule::CLOSED)
                           .pluck("prepared_variants.prepared_product_id", "products.availability", "product_variants.availability", "product_variants.name", "product_variants.options")
                           .select { |_, listing, variant, name, options| [ listing, variant ].include?(PREORDER) || worded?([ name, *options.to_h.values ]) }
                           .map(&:first).uniq
    end

    def worded?(words) = words.any? { |word| Normalization::Availability.normalize(word.to_s) == PREORDER }

    # { listing => the last time it became in stock }
    def arrived_at(listings)
      return {} if listings.empty?

      ProductChange.where(product_id: listings, change_type: "availability_change", field_name: "availability")
                   .where("new_value = ?::jsonb", IN_STOCK.to_json).group(:product_id).maximum(:detected_at)
    end
  end
end
