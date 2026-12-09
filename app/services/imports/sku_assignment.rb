module Imports
  # Gives the variants of a prepared product their SKUs (Imports::Sku) and
  # keeps them unique.
  #
  # Edition, colour and scale are part of a SKU only where the variants of
  # the product differ in them (owner, 2026-12-09): a product with one
  # variant is "studio-character", one offered in two scales adds the scale
  # and nothing else. A variant the supplier withdrew still counts, so that a
  # SKU does not change because another variant is gone; a variant that was
  # never offered (excluded) does not.
  #
  # A SKU that another prepared product already has means one of two things:
  # another statue of the same character by the same studio, or the same
  # statue listed twice. If this product has a theme, the theme tells them
  # apart and goes into the SKU. If not, a person has to look: the variant
  # gets no SKU, and the product is reported as a possible duplicate.
  #
  # A SKU a person set is left alone.
  class SkuAssignment
    Result = Data.define(:review, :notes, :theme_used)
    DISTINCTIONS = %w[color edition scale].freeze

    def self.call(prepared) = new(prepared).call

    def initialize(prepared)
      @prepared = prepared
    end

    def call
      active, inactive = @prepared.variants.partition(&:active?)
      offered = @prepared.variants.reject(&:excluded?)
      @differing = DISTINCTIONS.select { |name| offered.map { |variant| variant[name].presence }.uniq.size > 1 }
      free = active.reject { |variant| variant.locked?("sku") }
      wanted = build(free, theme: nil)
      theme_used = @prepared.theme.present? && taken_elsewhere(wanted.values).any?
      wanted = build(free, theme: @prepared.theme) if theme_used

      conflicts = taken_elsewhere(wanted.values)
      counts = (wanted.values.compact + (active - free).filter_map(&:sku)).map(&:downcase).tally
      review = []
      duplicates = wanted.select { |_variant, sku| sku && conflicts.key?(sku.downcase) }
      shared = wanted.select { |_variant, sku| sku && !conflicts.key?(sku.downcase) && counts[sku.downcase] > 1 }
      missing = wanted.select { |_variant, sku| sku.nil? }

      if duplicates.any?
        others = duplicates.values.map { |sku| "#{sku} (prepared product #{conflicts.fetch(sku.downcase).prepared_product_id})" }.uniq
        review << Reason.new(code: "possible_duplicate", detail: "The SKU is already in use: #{others.join(', ')}.")
      end
      review << Reason.new(code: "sku_not_unique", detail: "Several variants would share #{shared.values.uniq.join(', ')}.") if shared.any?
      review << Reason.new(code: "sku_incomplete", detail: incomplete(missing.keys)) if missing.any?

      assign(free, wanted.reject { |variant, _sku| duplicates.key?(variant) || shared.key?(variant) }, inactive)
      notes = theme_used ? [ Reason.new(code: "theme_in_sku", detail: "\"#{@prepared.theme}\" tells this statue apart from another of the same character.") ] : []
      Result.new(review: review, notes: notes, theme_used: theme_used)
    end

    private

    def build(variants, theme:)
      variants.index_with do |variant|
        # Among editions, a variant without one is not known, not plain.
        next nil if edition_missing?(variant)

        Sku.build(studio: @prepared.studio, character: @prepared.character, theme: theme, **@differing.to_h { |name| [ name.to_sym, variant[name] ] })
      end
    end

    def edition_missing?(variant) = @differing.include?("edition") && variant.edition.blank?

    # { sku in lower case => the other product's variant }
    def taken_elsewhere(skus)
      skus = skus.compact.map(&:downcase).uniq
      return {} if skus.empty?

      PreparedVariant.where("lower(sku) IN (?)", skus).where.not(prepared_product_id: @prepared.id).index_by { |variant| variant.sku.downcase }
    end

    def incomplete(variants)
      missing = []
      missing << "the studio" if Names.slug(@prepared.studio).empty?
      missing << "the character" if Names.slug(@prepared.character).empty?
      unknown = variants.select { |variant| edition_missing?(variant) }
      missing << "the edition of #{unknown.map(&:name).join(', ')}" if unknown.any?
      # What is left: a value no SKU can name, such as a scale of 1:4.5.
      missing << "an edition and a scale that a SKU can name" if missing.empty?
      "No SKU without #{missing.to_sentence}."
    end

    def assign(free, skus, inactive)
      PreparedVariant.transaction(requires_new: true) do
        # Cleared first: two variants may be about to exchange their SKUs.
        clear = (free + inactive.reject { |variant| variant.locked?("sku") }).select(&:sku)
        PreparedVariant.where(id: clear.map(&:id)).update_all(sku: nil) if clear.any?
        # The rows now are what the database holds: a SKU that is assigned
        # again unchanged must be written again.
        clear.each do |variant|
          variant.sku = nil
          variant.clear_attribute_changes([ :sku ])
        end

        (free + inactive).each do |variant|
          next if variant.locked?("sku")

          variant.prepare("derived", sku: skus[variant])
          variant.save!
        end
      end
    end
  end
end
