module Imports
  # Check 12 of the variants (docs/IMPORT.md, "Variants"): complete and
  # distinct. Over the variants a listing offers, each of edition, colour
  # and scale is there for all of them or for none, and no two are alike.
  # Pure: it is given what the variants end up with and says what is
  # missing.
  #
  #   Imports::VariantCompleteness.gaps([ [ "A", { "edition" => "Regular" } ], [ "B", { "edition" => nil } ] ])
  #   # => ["\"B\" has no edition, which other variants have."]
  #
  # Imports::VariantProposal checks a proposal with it. Imports::State asks
  # it whether a person's values settle the variants, before the step that
  # proposes them has read those values (#116).
  module VariantCompleteness
    FIELDS = { "edition" => "edition", "color" => "colour", "scale" => "scale" }.freeze

    module_function

    # rows: [ [ label, { "edition" => …, "color" => …, "scale" => … } ] ],
    # the variants that are offered, in their order. The sentences of what
    # is missing; none for a single variant.
    def gaps(rows)
      rows = rows.map { |label, values| [ label, FIELDS.keys.index_with { |field| values[field].presence } ] }
      return [] if rows.size < 2

      found = FIELDS.filter_map do |field, word|
        missing = rows.select { |_label, values| values[field].nil? }
        next if missing.empty? || missing.size == rows.size

        "#{missing.map { |label, _| "\"#{label}\"" }.join(', ')} #{missing.one? ? 'has' : 'have'} no #{word}, which other variants have."
      end
      rows.group_by { |_label, values| values.values }.each_value do |alike|
        next if alike.size < 2

        found << "#{alike.map { |label, _| "\"#{label}\"" }.join(' and ')} would be alike: #{alike.first.last.values.compact.join(' / ').presence || 'nothing tells them apart'}."
      end
      found
    end

    # Whether the variants of a prepared product are a person's as they
    # stand: every one that is offered (not withdrawn, not left out) is the
    # shop's or has its edition from a person, and nothing is missing among
    # them. What the supplier's options read is then no reason to wait.
    def settled?(variants)
      offered = variants.reject { |variant| variant.withdrawn? || variant.excluded? }
      return false unless offered.any? && offered.all? { |variant| variant.shop_variant.present? || (variant.locked?("edition") && variant.edition.present?) }

      gaps(offered.map { |variant| [ variant.variant_key, FIELDS.keys.index_with { |field| variant.public_send(field) } ] }).empty?
    end
  end
end
