module Imports
  module Steps
    # What the letters of the product's variants stand for, as the
    # description says it: "A: Kim Dokja" (owner, 2026-12-23, #117;
    # docs/IMPORT.md, "What the letters stand for"; Imports::VersionLines).
    # Code only: the lines are the supplier's words, from the option values
    # and from the labelled lines of its description, and no model is asked.
    # The only step that writes prepared_version_lines.
    #
    # A line a person wrote is theirs and left alone, row and all. A letter
    # nothing says the meaning of gets no line and a note, and nothing
    # waits for it. A row whose label no active variant holds is kept as it
    # is, so that a person's text is there when the variant returns.
    #
    # It writes import tables only, also for a product the shop has: what
    # the shop has of a description is not changed by it.
    class ExplainVersions < Base
      step "version_lines"
      requires "variant_values"

      # The record a migration wrote for every product without a lettered
      # variant that was prepared before the step existed. It is no digest;
      # it holds while the product has no lettered variant.
      BEFORE = "before-version-lines".freeze

      # The rule, the variants that hold a letter or a set with their
      # editions and option values, what the description's lines labelled
      # with the letters say, and the lines a person set. Not the lines the
      # step writes itself. A product without a letter reads nothing of the
      # variants: its input does not move with them.
      def input
        {
          "rule" => VersionLines::VERSION,
          "variants" => rule.letters.any? ? labelled.map { |variant| [ variant.edition, variant.options.sort ] }.sort : [],
          "description" => rule.worded,
          "locked" => prepared.version_lines.select { |row| row.locked?("text") }.map { |row| [ row.label, row.text ] }.sort_by(&:first)
        }
      end

      # The marker of the migration holds only while no variant holds a
      # letter: a product that gets one is due.
      def alternate_fingerprints = rule.letters.empty? ? [ BEFORE ] : []

      def call
        found = rule.lines.index_by(&:label)
        rows = prepared.version_lines.index_by(&:label)
        PreparedVersionLine.transaction do
          rule.labels.each do |label|
            line = found[label]
            row = rows[label] || (prepared.version_lines.build(label: label) if line) or next
            rows[label] = row
            # A person's line: neither its text nor where code would take one from.
            next if row.locked?("text")

            row.prepare(line&.origin || "derived", text: line&.text)
            row.assign_attributes(source: line&.source, details: line&.details || {})
            row.save! if row.changed?
          end
        end
        report(rows)
      end

      private

      def rule = @rule ||= VersionLines.new(variants: variants, description: ListingDescription.for(product))

      # The active variants with the option values of their listing's
      # variant, each without a scale of the form 1:N it states: an option
      # that is nothing but a scale tells no letters apart.
      def variants
        listed = product.variants.index_by(&:variant_key)
        prepared.active_variants.map do |variant|
          options = listed[variant.variant_key] ? VariantProposal.options_of(listed[variant.variant_key]) : []
          VersionLines::Variant.new(edition: variant.edition, options: options.to_h { |name, text| [ name, VariantReading.scale(text).last ] }.compact_blank)
        end
      end

      def labelled = variants.select { |variant| VersionLines.letter_of(variant.edition) || VersionLines.set?(variant.edition) }

      def report(rows)
        letters = rule.letters
        missing = letters.reject { |letter| rows[letter]&.locked?("text") || rows[letter]&.text.present? }
        notes = missing.any? ? [ reason("version_lines_missing", missing_detail(missing)) ] : []
        lines = rule.labels.filter_map { |label| [ label, rows[label].locked?("text") ? "person" : rows[label].source ] if rows[label]&.text.present? }.to_h
        outcome(details: { "letters" => letters, "option" => rule.option, "lines" => lines, "missing" => missing }.compact, notes: notes)
      end

      def missing_detail(letters)
        one = letters.one?
        "The description does not say what #{letters.to_sentence} #{one ? 'stands' : 'stand'} for: neither the supplier's option values nor a labelled line of its " \
          "description names #{one ? 'it' : 'them'}. Write the #{one ? 'line' : 'lines'} under \"What the letters stand for\"."
      end
    end
  end
end
