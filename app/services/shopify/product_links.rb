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
  # the shop. So is the word that a product of the shop is another statue.
  class ProductLinks
    # matches: what the shop has. taken: the IDs among them another prepared
    # product is linked to. others: the IDs among them a person said are
    # other statues than this product. certain: the one match that needs no
    # second look, which is the one product with the whole title.
    Proposal = Data.define(:prepared, :matches, :taken, :others, :certain)

    # Decisions on a match that was read before (shop_pushes.matches): what
    # the admin interface offers. The shop is not asked again.
    def self.link_match(prepared, match, by:)
      Imports::Decisions.new(prepared, by: by).link_shop_product(match.product_id, title: match.title, basis: match.basis)
    end

    def self.declare_other_statue(prepared, match, by:)
      Imports::Decisions.new(prepared, by: by).declare_other_statue(match.product_id, title: match.title, basis: match.basis, skus: match.skus)
    end

    def initialize(existing: ExistingProducts.new, references: References.new)
      @existing = existing
      @references = references
    end

    def proposal(prepared)
      plan = ProductPlan.call(prepared, references: @references)
      matches = @existing.matches(
        skus: plan.skus, title: prepared.title, studio: plan.product&.dig("vendor") || prepared.studio, character: prepared.character
      )
      ids = matches.map(&:product_id)
      taken = ShopProduct.where(shopify_product_id: ids).where.not(prepared_product_id: prepared.id).pluck(:shopify_product_id)
      others = prepared.other_statues.map(&:shopify_product_id) & ids
      Proposal.new(prepared: prepared, matches: matches, taken: taken, others: others, certain: certain(matches, taken + others))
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

    # Says that a product the shop finds for this one is another statue.
    # Only such a product: one that is not found stands in nobody's way, and
    # what it was found by is part of the decision.
    def declare_other_statue(prepared, id, by:)
      id = ShopProduct.gid(id)
      match = proposal(prepared).matches.find { |found| found.product_id == id }
      raise Imports::Error, "The shop finds no product #{id} for this one: there is nothing to tell apart." unless match

      self.class.declare_other_statue(prepared, match, by: by)
    end

    private

    # The one product with the whole title, unless another product of the
    # shop has one of the SKUs: then two things point two ways. Not one a
    # person said is another statue, nor one that is linked elsewhere.
    def certain(matches, excluded)
      titled = matches.select(&:titled?)
      return nil unless titled.one? && excluded.exclude?(titled.first.product_id)

      titled.first unless matches.any? { |match| match.sku? && !match.titled? }
    end
  end
end
