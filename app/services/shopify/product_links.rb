module Shopify
  # Finds the product of the shop a prepared product is, and links the two:
  # the controlled way existing products of the shop come to the import.
  #
  #   links = Shopify::ProductLinks.new
  #   proposal = links.proposal(prepared)
  #   links.link_certain(proposal, by: "anna@example.com")
  #
  # Asking the shop is a query. A link is a person's decision
  # (Imports::Decisions) and a row of this application; nothing is written to
  # the shop.
  class ProductLinks
    # matches: what the shop has. taken: the IDs among them another prepared
    # product is linked to. certain: the one match that needs no second look,
    # which is the one product with the whole title.
    Proposal = Data.define(:prepared, :matches, :taken, :certain)

    def initialize(existing: ExistingProducts.new, references: References.new)
      @existing = existing
      @references = references
    end

    def proposal(prepared)
      plan = ProductPlan.call(prepared, references: @references)
      matches = @existing.matches(
        skus: plan.skus, title: prepared.title, studio: plan.product&.dig("vendor") || prepared.studio, character: prepared.character
      )
      taken = ShopProduct.where(shopify_product_id: matches.map(&:product_id)).where.not(prepared_product_id: prepared.id).pluck(:shopify_product_id)
      Proposal.new(prepared: prepared, matches: matches, taken: taken, certain: certain(matches, taken))
    end

    # Links the product when exactly one product of the shop has its whole
    # title. Anything less is a person's call, a SKU alone included. True
    # when a link was made.
    def link_certain(proposal, by:)
      match = proposal.certain or return false

      Imports::Decisions.new(proposal.prepared, by: by).link_shop_product(match.product_id, title: match.title, basis: match.basis)
    end

    # Links the product a person named. The shop is asked whether it has it.
    def link(prepared, id, by:)
      found = @existing.find(id) or raise Imports::Error, "The shop has no product #{ShopProduct.gid(id)}."
      basis = proposal(prepared).matches.find { |match| match.product_id == found["product_id"] }&.basis || "manual"
      Imports::Decisions.new(prepared, by: by).link_shop_product(found["product_id"], title: found["title"], basis: basis)
    end

    private

    # The one product with the whole title, unless another product of the
    # shop has one of the SKUs: then two things point two ways.
    def certain(matches, taken)
      titled = matches.select(&:titled?)
      return nil unless titled.one? && taken.exclude?(titled.first.product_id)

      titled.first unless matches.any? { |match| match.sku? && !match.titled? }
    end
  end
end
