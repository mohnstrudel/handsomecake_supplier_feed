module Imports
  module Steps
    # The description in the shop's other languages (Ai::Tasks::Translate).
    # A language whose translation is incomplete is not stored.
    #
    # With it, in the same call, the lines that say what the versions are,
    # where they are words and no names (#117; docs/IMPORT.md, "The languages
    # of a line"; VersionLines.translatable). They are stored with their line
    # (PreparedVersionLine), not in the translations. A language whose lines
    # did not pass the checks of code keeps the English ones, and the
    # product's reasons say so while that is so (.untranslated). A person's
    # translations are not touched, and neither is a person's line in a
    # language.
    #
    # The lines cost the description nothing: a description that was
    # translated before stays as it is, and one the answer with the lines
    # refuses or lacks a part of is asked for without them, as before there
    # were lines. And they are asked about only where they are sent, with a
    # product the shop does not have yet: for a product of the shop this
    # step is what it was, so that no line keeps its stock or its prices
    # waiting for a model.
    class TranslateDescription < Base
      step "translation"
      requires "copy", "version_lines"

      # The languages that lack words for a line the step asked about, as
      # things stand now, { language => [[label, English line], …] }: the
      # lines of the language as the step left them, while one of them still
      # has no words there. A line a person has written since, and one that
      # is another line now, is not open. None for a product of the shop.
      def self.untranslated(prepared, record)
        asked = record&.succeeded? && record.details["untranslated"].presence
        return {} if !asked || prepared.shop_product

        rows = prepared.version_lines.reload.index_by(&:label)
        asked.select { |language, lines| lines.any? { |label, text| rows[label]&.text == text && rows[label].needs_translation?(language) } }
      end

      # The lines are part of it only where there are some: for every other
      # product the input is what it was, and its record holds.
      def input = described.merge({ "lines" => lines.presence }.compact)

      # A product that came into the shop keeps the record it had with its
      # lines, whatever becomes of them: only its description counts.
      def alternate_fingerprints
        return [] unless prepared.shop_product && record&.succeeded? && record.details.dig("description", "of") == description_digest

        [ record.input_fingerprint ].compact
      end

      # What the step before left of the description, for a run that asks
      # about its lines alone.
      def carried_details = { "description" => translated_before }.compact

      def call
        locked = prepared.locked?("translations")
        before = translated_before || ({ "of" => description_digest, "locked" => true, "review" => [] } if locked)
        return outcome(details: { "locked" => true }) if locked && lines.empty?
        return store(nil, details: { "translated" => [] }) if prepared.copy.blank?
        return finish(before) if before && open_rows.empty?

        context.require_model!
        answer = translate(lines)
        store_lines(answer.lines)
        return finish(before) if before

        answer = translate([]) if lines.any? && !answer.complete?
        return store(nil, details: { "translated" => [], **asked.slice("lines") }, review: [ reason("translation_refused", answer.refusal.to_s.truncate(200)) ]) if answer.refused?

        complete = answer.translations.except(*answer.incomplete)
        review = answer.incomplete.any? ? [ { "code" => "translation_incomplete", "detail" => "Incomplete: #{answer.incomplete.join(', ')}." } ] : []
        prepared.prepare("model", translations: complete.presence)
        prepared.save!
        finish("of" => description_digest, "translated" => complete.keys, "review" => review)
      end

      private

      def described = { "copy" => prepared.copy, "locked" => prepared.locked?("translations") }
      def description_digest = @description_digest ||= Fingerprint.digest(described)
      def record = prepared.steps.detect { |step| step.name == self.class.step_name }

      # How the description's translation ended for the present description,
      # { "of", "translated" or "locked", "review" }, where an earlier run
      # settled it and only the lines are another matter since. nil where
      # the step is asked to run again for the same input (a person's wish),
      # or was never done. Read once, before a run takes the record.
      def translated_before
        return @translated_before if defined?(@translated_before)

        @translated_before = (settled_description if record&.input_fingerprint.present? && !(record.succeeded? && recorded?(record)))
      end

      def settled_description
        known = record.details["description"]
        if known.nil? && record.succeeded?
          known = { "of" => record.input_fingerprint, **record.details.slice("translated", "locked"), "review" => record.reasons("review") }
        end
        known if known && known["of"] == description_digest && (known["locked"] || prepared.translations.present?)
      end

      # [[label, text], …]. None without a description, and none for a
      # product of the shop: neither gets a line from here.
      def lines
        @lines ||= prepared.copy.blank? || prepared.shop_product ? [] : VersionLines.translatable(prepared.version_lines.to_a, prepared.active_variants.to_a, names)
      end

      def names = @names ||= LineNames.for(prepared, product)

      def translate(lines)
        Ai::Tasks::Translate.new(client: context.client).call(product, copy: prepared.copy, lines: lines, names: names)
      end

      # Which labels were asked about, for a person and for Imports::Decisions.
      def asked = lines.any? ? { "lines" => lines.map(&:first), "untranslated" => untranslated.presence }.compact : {}

      def line_rows = prepared.version_lines.index_by(&:label).values_at(*lines.map(&:first))
      def open_rows = line_rows.select { |row| PreparedVersionLine::LANGUAGES.each_key.any? { |language| row.needs_translation?(language) } }

      # { language => [[label, text], …] }: the lines without words there.
      def untranslated
        PreparedVersionLine::LANGUAGES.keys.index_with { |language| line_rows.select { |row| row.needs_translation?(language) }.map { |row| [ row.label, row.text ] } }.compact_blank
      end

      # translated: { language => { label => its translation } }. A language
      # without keeps for each line the translation it has of that very
      # line, and has none for the others, so that the English ones stand.
      def store_lines(translated)
        PreparedVersionLine.transaction do
          line_rows.each do |row|
            PreparedVersionLine::LANGUAGES.each_key do |language|
              text = translated.dig(language, row.label) || row.translation(language)
              row.prepare("model", PreparedVersionLine.field_of(language) => row.translated(text))
            end
            row.save! if row.changed?
          end
        end
      end

      # The record of a product with lines keeps what became of its
      # description too; that of every other product is what it was.
      def finish(description)
        details = description.slice("translated", "locked")
        details = details.merge(asked, "description" => description) if lines.any?
        outcome(details: details, review: description["review"].map { |entry| reason(entry["code"], entry["detail"]) })
      end

      def store(translations, **parts)
        prepared.prepare("model", translations: translations)
        prepared.save!
        outcome(**parts)
      end
    end
  end
end
