module Imports
  # How many listings that wait for a person because of their variants
  # have something in the supplier's description the variant question
  # carries (owner, 2026-12-21, #96, BG), and how many have an option of
  # versions that holds nothing, which #101 asks again once, and how many
  # #116 reads once more by code: the free count before and after the
  # deploy, beside `bin/rails imports:status`. Reads the database and
  # nothing else: it asks no model, writes no row and queues no job.
  #
  #   Imports::VariantEvidence.new.counts   # => Counts(waiting: 12, with_lines: 3, naming: 2, pending: 4, pairs: 1, set: 0, held: 2)
  #   Imports::VariantEvidence.lines(product) # => ["*Configuration", …]
  class VariantEvidence
    # waiting: products not in the shop with an open reason of the step
    # variant_values that leaves them to a person (variant_values_missing,
    # or variant_values_unconfirmed nobody accepted); with_lines: of them,
    # those whose description leaves a line after the cut; naming: of
    # those, the ones with a line that names one of their option values;
    # pending: of the waiting, those with an option of versions none of
    # whose variants holds a value (VariantProposal#pending_options, as the
    # step itself asks); pairs: of the waiting, those whose two options are
    # put together (#116), and set: those whose every variant has its
    # edition from a person, each as the step itself says
    # (Steps::ProposeVariantValues#read_again). held: listings not in the
    # shop, waiting or not, whose two options would be put together but for
    # editions or colours their variants hold from an earlier run (bare
    # letters, mostly): those stay, and a person sets other ones.
    Counts = Data.define(:waiting, :with_lines, :naming, :pending, :pairs, :set, :held)

    # The lines the question would carry for a supplier's listing.
    def self.lines(product) = ListingDescription.for(product).lines

    def counts
      waiting = waiting_products
      all = waiting.map { |prepared| [ prepared, ListingDescription.for(prepared.supplier_product) ] }
      described = all.select { |_prepared, description| description.any? }
      naming = described.count { |prepared, description| values(prepared.supplier_product).any? { |value| description.naming(value).any? } }
      again = waiting.map { |prepared| read_again(prepared) }.tally
      Counts.new(
        waiting: waiting.size, with_lines: described.size, naming: naming, pending: all.count { |prepared, description| pending?(prepared, description) },
        pairs: again.fetch(:pair, 0), set: again.fetch(:set, 0), held: held
      )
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
      VariantProposal.new(
        values: shop_values, listed: prepared.supplier_product.variants.to_a, prepared: prepared.variants.to_a, description: description,
        title: prepared.supplier_product.original_title
      ).pending_options.any?
    end

    # The step's own word, from the database: nothing is run.
    def read_again(prepared) = step(prepared).read_again

    def held
      PreparedProduct.where.missing(:shop_product).includes(variants: :shop_variant, supplier_product: [ :supplier, :variants ]).find_each.count do |prepared|
        prepared.supplier_product && step(prepared).pair_held?
      end
    end

    def step(prepared)
      context = Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
      Steps::ProposeVariantValues.new(context)
    end

    def shop_values = @shop_values ||= ShopValues.new
    def values(product) = product.variants.flat_map { |variant| VariantProposal.options_of(variant).map(&:last) }.uniq
  end
end
