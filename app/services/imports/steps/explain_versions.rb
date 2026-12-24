module Imports
  module Steps
    # What the letters of the product's variants stand for, as the
    # description says it: "A: Kim Dokja" (owner, 2026-12-23, #117;
    # docs/IMPORT.md, "What the letters stand for"; Imports::VersionLines).
    # Code only: the lines are the supplier's words, from the option values
    # and from the labelled lines of its description, and no model is asked.
    # The only step that writes a line's text; the step "translation" writes
    # its translations.
    #
    # A line a person wrote is theirs and left alone, row and all; where its
    # letter moved to other variants since, it is kept, not sent and noted
    # (VersionLines.outdated?). A letter nothing says the meaning of gets
    # no line and a note, and nothing waits for it. A row whose label no active variant holds is kept as it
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

      # Whether a record of the step says the lines were written for the
      # product as it was then: succeeded, with a digest of its own (not
      # handed back by a decision, and not the marker of the deploy). Until
      # then a letter without a line is not "nothing says it": nobody looked.
      def self.written?(record) = record.present? && record.succeeded? && record.input_fingerprint.present? && record.input_fingerprint != BEFORE

      # The rule; the variants that hold a letter or a set, with the keys of
      # their listing's variants, their editions and option values; every
      # value the listing offers of the option that tells the letters
      # apart; what the description's lines labelled with the letters say,
      # and every letter its lines are labelled with; and the lines a person
      # set, with the variants their label was on, and those they set in
      # another language, with the English line each is of. Not the lines the
      # step writes itself. A product without a letter reads nothing of the
      # variants and nothing of the rule: its input moves with neither, so
      # that a later change of the rule makes no such product due. Where a
      # set is the set of two options that are put together (#116), that is
      # named too: it rests on the shop's entries and the listing's title.
      # So are the supplier's words for the extra the "Exclusive" editions
      # stand for, where they do: that rests on who gave the editions too.
      def input
        lettered = rule.letters.any?
        {
          "rule" => (VersionLines::VERSION if lettered),
          "variants" => lettered ? rule.labelled.map { |variant| [ variant.edition, variant.variant_key, variant.options.sort ] }.sort : [],
          "offered" => rule.offered,
          "description" => { "worded" => rule.worded, "labels" => rule.labelled_letters },
          "locked" => prepared.version_lines.select { |row| row.locked?("text") }.map { |row| [ row.label, row.text, row.details.to_h["held_by"] ] }.sort_by(&:first)
        }.merge({ "pair_sets" => rule.pair_sets, "extra" => rule.extra, "translations" => own_translations.presence }.compact)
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

      def rule = @rule ||= VersionLines.for(prepared, product)

      # What a person wrote in another language, [[label, language, the English line it is of], …].
      def own_translations
        prepared.version_lines.flat_map do |row|
          PreparedVersionLine::LANGUAGES.keys.filter_map { |language| [ row.label, language, row.translations.dig(language, "of") ] if row.locked?(PreparedVersionLine.field_of(language)) && row.translations.to_h[language] }
        end.sort
      end

      # The lines a person wrote in another language for another English
      # line than there is now, ["A (German)", …].
      def outdated_translations(rows)
        rows.values_at(*rule.labels).compact.flat_map do |row|
          PreparedVersionLine::LANGUAGES.filter_map { |language, name| "#{row.label} (#{name})" if row.translation_outdated?(language) }
        end
      end

      # A person's line whose label moved to other variants is neither
      # missing nor a line: it is theirs, kept, and not sent until they say
      # so again (VersionLines.outdated?).
      def report(rows)
        letters = rule.letters
        outdated = rule.labels.select { |label| rows[label] && VersionLines.outdated?(rows[label], prepared.active_variants) }
        # A person's line, outdated or not, is theirs: its letter is not missing.
        missing = letters.reject { |letter| rows[letter]&.locked?("text") || rows[letter]&.text.present? }
        notes = []
        notes << reason("version_lines_missing", missing_detail(missing)) if missing.any?
        unnamed = rule.unnamed_extra unless rows[VersionLines::EXCLUSIVE]&.locked?("text")
        notes << reason("version_lines_missing", unnamed_detail(unnamed)) if unnamed
        notes << reason("version_lines_outdated", outdated_detail(outdated)) if outdated.any?
        translations = outdated_translations(rows)
        notes << reason("version_lines_outdated", outdated_translations_detail(translations)) if translations.any?
        lines = (rule.labels - outdated).filter_map { |label| [ label, rows[label].locked?("text") ? "person" : rows[label].source ] if rows[label]&.text.present? }.to_h
        outcome(details: { "letters" => letters, "option" => rule.option, "lines" => lines, "missing" => missing, "outdated" => outdated.presence, "outdated_translations" => translations.presence }.compact, notes: notes)
      end

      def outdated_detail(labels)
        one = labels.one?
        "A person wrote the #{one ? 'line' : 'lines'} of #{labels.to_sentence} when #{one ? 'it was' : 'they were'} on other variants than now: " \
          "#{one ? 'it is' : 'they are'} kept and not sent. Under \"What the letters stand for\", confirm #{one ? 'it' : 'them'}, change #{one ? 'it' : 'them'} or unlock #{one ? 'it' : 'them'}."
      end

      def outdated_translations_detail(lines)
        one = lines.one?
        "A person wrote the #{one ? 'line' : 'lines'} of #{lines.to_sentence} for another English line than there is now: #{one ? 'it is' : 'they are'} kept and not sent. " \
          "Under \"What the letters stand for\", confirm #{one ? 'it' : 'them'}, change #{one ? 'it' : 'them'} or unlock #{one ? 'it' : 'them'}."
      end

      def unnamed_detail(words)
        "The description does not say what \"#{VersionLines::EXCLUSIVE}\" adds: the supplier calls the extra \"#{words.truncate(PreparedVersionLine::LIMIT)}\", which names no thing code is sure of. " \
          "Write the line under \"What the letters stand for\"."
      end

      def missing_detail(letters)
        one = letters.one?
        "The description does not say what #{letters.to_sentence} #{one ? 'stands' : 'stand'} for: neither the supplier's option values nor a labelled line of its " \
          "description names #{one ? 'it' : 'them'}. Write the #{one ? 'line' : 'lines'} under \"What the letters stand for\"."
      end
    end
  end
end
