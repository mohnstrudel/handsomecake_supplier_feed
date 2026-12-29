module Admin
  # What a person chooses when they join a new listing to a product that was
  # taken in for its stock (#170; Imports::Successors::TakenIn): for each
  # variant of the shop, which variant of the new listing it is, or that it
  # is none of them. What code found is chosen beforehand; the rest is open.
  # From the database alone, for the panel "A successor listing"; the
  # decision checks what comes back (Imports::Decisions#join_successor).
  class SuccessorPairs
    # id: the prepared variant's; listed: the variant of the old listing it is
    # paired with, or nil; chosen: the key of the new listing's variant, or nil;
    # earlier: it stayed with a listing before the old one at another join.
    Row = Data.define(:id, :sku, :listed, :chosen, :earlier)

    # old, fresh: the words for what is left over of the product's listing
    # and of the new one; earlier: how many variants of the product stayed
    # with a listing before that at another join and have no pair here.
    LeftOver = Data.define(:old, :fresh, :earlier)

    # What is left over on each side of a stored proposal (basis["unpaired"]),
    # in the words the two listings have for it. By the listings themselves,
    # so that it says the same after a join; a variant a listing no longer has
    # is counted.
    def self.left_over(candidate, &words)
      unpaired = candidate.basis.to_h["unpaired"].to_h
      earlier, own = Array(unpaired["product"]).partition { |key| Imports::Successors::Join.left?(key, candidate.former_product_id) }
      LeftOver.new(old: named(own, candidate.former_product, &words), fresh: named(unpaired["listing"], candidate.product, &words), earlier: earlier.size)
    end

    def self.named(keys, listing, &words)
      rows = listing ? listing.variants.index_by(&:variant_key) : {}
      known, others = Array(keys).partition { |key| rows.key?(key) }
      [ *rows.values_at(*known).map(&words), ("#{others.size} #{known.any? ? 'more' : 'variant'.pluralize(others.size)}" if others.any?) ].compact
    end
    private_class_method :named

    def initialize(old, fresh)
      @old = old
      @fresh = fresh
      @taken_in = Imports::Successors::TakenIn.new(old)
      @pairing = Imports::Successors::Rule.new.pairing(old, fresh)
    end

    # The import keeps the product's stock: it follows the new listing from the join on.
    def stock_kept? = @stock_kept ||= @old.shop_product.stock_kept?

    def rows
      @rows ||= begin
        found = @taken_in.proposed(@pairing&.pairs.to_a, offered, @fresh.supplier_product)
        @taken_in.in_shop.map do |read|
          variant = read.variant
          Row.new(id: variant.id, sku: variant.shop_variant.sku || variant.shop_variant.shopify_variant_id, listed: variant.supplier_variant, chosen: found[variant.id]&.variant_key,
                  earlier: Imports::Successors::Join.left?(variant.variant_key, @old.supplier_product&.id))
        end
      end
    end

    # [ [ the variant of the new listing, its key ] ]
    def listed = offered.filter_map { |variant| [ variant.supplier_variant, variant.variant_key ] if variant.supplier_variant }

    private

    def offered = @offered ||= @fresh.variants.reject(&:withdrawn?)
  end
end
