module Admin
  # What a person chooses when they join a new listing to a product that was
  # taken in for its stock (#170; Imports::Successors::TakenIn): for each
  # variant of the shop, which variant of the new listing it is, or that it
  # is none of them. What code found is chosen beforehand; the rest is open.
  # From the database alone, for the panel "A successor listing"; the
  # decision checks what comes back (Imports::Decisions#join_successor).
  class SuccessorPairs
    # id: the prepared variant's; listed: the variant of the old listing it is
    # paired with, or nil; chosen: the key of the new listing's variant, or nil.
    Row = Data.define(:id, :sku, :listed, :chosen)

    def initialize(old, fresh)
      @fresh = fresh
      @taken_in = Imports::Successors::TakenIn.new(old)
      @pairing = Imports::Successors::Rule.new.pairing(old, fresh)
    end

    def rows
      @rows ||= begin
        found = @taken_in.proposed(@pairing&.pairs.to_a, offered, @fresh.supplier_product)
        @taken_in.in_shop.map do |read|
          variant = read.variant
          Row.new(id: variant.id, sku: variant.shop_variant.sku || variant.shop_variant.shopify_variant_id, listed: variant.supplier_variant, chosen: found[variant.id]&.variant_key)
        end
      end
    end

    # [ [ the variant of the new listing, its key ] ]
    def listed = offered.filter_map { |variant| [ variant.supplier_variant, variant.variant_key ] if variant.supplier_variant }

    private

    def offered = @offered ||= @fresh.variants.reject(&:withdrawn?)
  end
end
