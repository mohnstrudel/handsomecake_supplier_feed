module Stock
  module Storemate
    # Units sold and not linked yet that StoreMate names under another of its
    # products or variants than the purchases of a variant of the shop, and
    # that may be units of it all the same (#21; docs/SHOPIFY.md, "StoreMate
    # over its API"): the variant has a doubt then. For a reading of the API
    # alone; an upload's second file has StoreMate's numbers and no other.
    #
    # An entry that names a variant of the shop is about that one. One that
    # names none may be about any variant of the products of the shop that
    # StoreMate's product has purchases of, and about the variant with the
    # SKU of its purchases. The entry itself has neither: one without a number
    # of the shop and without a purchase cannot be told. A title says nothing.
    class SalesElsewhere
      # placed: { [ StoreMate's product, its variant ] => the shop's number of the variant its sales are taken off }.
      def initialize(upload:, purchases:, placed:)
        @entries = upload.api? ? upload.unlinked_sales_titles : []
        @purchases = purchases
        @placed = placed
      end

      # The entries (StoremateUpload#unlinked_sales_titles) that may be about this variant of the shop.
      def of(variant_id:, product_id:, sku:)
        return [] if @entries.empty?

        [ [ :variant, variant_id ], [ :product, product_id ], [ :sku, sku.presence&.downcase ] ].flat_map { |key| about.fetch(key, []) }.uniq
      end

      private

      # { [ what is named, its value ] => entries }
      def about
        @about ||= @entries.each_with_object({}) { |entry, found| names(entry).each { |key| (found[key] ||= []) << entry } }
      end

      def names(entry)
        pair = entry.values_at("product", "variant")
        named = entry["shopify_variant_id"]
        return (named == @placed[pair] ? [] : [ [ :variant, named ] ]) if named
        return [] if @placed.key?(pair)

        rows = of_product.fetch(entry["product"], [])
        skus = rows.select { |row| row.storemate_variant_id && row.storemate_variant_id == entry["variant"] }.filter_map { |row| row.sku&.downcase }
        rows.filter_map(&:shopify_product_id).uniq.map { |id| [ :product, id ] } + skus.uniq.map { |sku| [ :sku, sku ] }
      end

      def of_product
        @of_product ||= @entries.to_set { |entry| entry["product"] }.then { |products| @purchases.select { |row| products.include?(row.storemate_product_id) }.group_by(&:storemate_product_id) }
      end
    end
  end
end
