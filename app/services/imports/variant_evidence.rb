module Imports
  # How many listings that wait for a person because of their variants
  # have something in the supplier's description the variant question
  # carries (owner, 2026-12-21, #96, BG), and how many have an option of
  # versions that holds nothing, which #101 asks again once: the free count
  # before and after the deploy, beside `bin/rails imports:status`. Reads
  # the database and nothing else: it asks no model, writes no row and
  # queues no job.
  #
  #   Imports::VariantEvidence.new.counts   # => Counts(waiting: 12, with_lines: 3, naming: 2, pending: 4)
  #   Imports::VariantEvidence.lines(product) # => ["*Configuration", …]
  class VariantEvidence
    # waiting: products not in the shop with an open reason of the step
    # variant_values that leaves them to a person (variant_values_missing,
    # or variant_values_unconfirmed nobody accepted); with_lines: of them,
    # those whose description leaves a line after the cut; naming: of
    # those, the ones with a line that names one of their option values;
    # pending: of the waiting, those with an option of versions none of
    # whose variants holds a value (VariantProposal#pending_options, as the
    # step itself asks).
    Counts = Data.define(:waiting, :with_lines, :naming, :pending)

    # The lines the question would carry for a supplier's listing.
    def self.lines(product) = ListingDescription.for(product).lines

    def counts
      waiting = waiting_products
      all = waiting.map { |prepared| [ prepared, ListingDescription.for(prepared.supplier_product) ] }
      described = all.select { |_prepared, description| description.any? }
      naming = described.count { |prepared, description| values(prepared.supplier_product).any? { |value| description.naming(value).any? } }
      Counts.new(waiting: waiting.size, with_lines: described.size, naming: naming, pending: all.count { |prepared, description| pending?(prepared, description) })
    end

    private

    def waiting_products
      PreparedProduct.where.missing(:shop_product).includes(variants: :shop_variant, supplier_product: [ :supplier, :variants ]).find_each.select do |prepared|
        prepared.supplier_product && prepared.open_review_reasons.any? do |entry|
          entry["step"] == Steps::ProposeVariantValues.step_name && Steps::ProposeVariantValues::WAITING.include?(entry["code"])
        end
      end
    end

    def pending?(prepared, description)
      VariantProposal.new(values: shop_values, listed: prepared.supplier_product.variants.to_a, prepared: prepared.variants.to_a, description: description).pending_options.any?
    end

    def shop_values = @shop_values ||= ShopValues.new
    def values(product) = product.variants.flat_map { |variant| VariantProposal.options_of(variant).map(&:last) }.uniq
  end
end
