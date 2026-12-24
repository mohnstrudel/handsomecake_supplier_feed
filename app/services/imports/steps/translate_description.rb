module Imports
  module Steps
    # The description in the shop's other languages (Ai::Tasks::Translate).
    # A language whose translation is incomplete is not stored.
    #
    # With it, in the same call, the lines that say what the versions are,
    # where they are words and no names (#117; docs/IMPORT.md, "The languages
    # of a line"; VersionLines.translatable). They are stored with their line
    # (PreparedVersionLine), not in the translations. A language whose lines
    # did not pass the checks of code keeps the English ones, and the reason
    # says so. The lines never cost the description its translation: where
    # the answer with them is refused or lacks a part of the description,
    # that is asked for without them, as before there were lines. A
    # person's translations are not touched, and neither is a person's line
    # in a language.
    class TranslateDescription < Base
      step "translation"
      requires "copy", "version_lines"

      # The lines are part of it only where there are some: for every other
      # product the input is what it was, and its record holds.
      def input
        { "copy" => prepared.copy, "locked" => prepared.locked?("translations") }.merge({ "lines" => lines.presence }.compact)
      end

      def call
        locked = prepared.locked?("translations")
        return outcome(details: { "locked" => true }) if locked && lines.empty?
        return store(nil, details: { "translated" => [] }) if prepared.copy.blank?

        context.require_model!
        answer = translate(lines)
        store_lines(answer.lines)
        untranslated = untranslated_lines
        return outcome(details: { "locked" => true, **asked }, review: incomplete([], untranslated)) if locked

        answer = translate([]) if lines.any? && !answer.complete?
        return store(nil, details: { "translated" => [], **asked }, review: [ reason("translation_refused", answer.refusal.to_s.truncate(200)) ]) if answer.refused?

        complete = answer.translations.except(*answer.incomplete)
        store(complete.presence, details: { "translated" => complete.keys, **asked }, review: incomplete(answer.incomplete, untranslated))
      end

      private

      # [[label, text], …]. None without a description: the shop then gets no line either.
      def lines
        @lines ||= prepared.copy.blank? ? [] : VersionLines.translatable(prepared.version_lines.to_a, prepared.active_variants.to_a, names)
      end

      def names = @names ||= LineNames.for(prepared, product)

      def translate(lines)
        Ai::Tasks::Translate.new(client: context.client).call(product, copy: prepared.copy, lines: lines.map(&:last).uniq, names: names)
      end

      # Which labels were asked about, for a person and for Imports::Decisions.
      def asked = lines.any? ? { "lines" => lines.map(&:first) } : {}

      def line_rows = prepared.version_lines.index_by(&:label).values_at(*lines.map(&:first))

      # translated: { language => { English line => its translation } }. A
      # language without gives its lines none, so that the English ones stand.
      def store_lines(translated)
        PreparedVersionLine.transaction do
          line_rows.each do |row|
            PreparedVersionLine::LANGUAGES.each_key do |language|
              row.prepare("model", PreparedVersionLine.field_of(language) => row.translated(translated.dig(language, row.text)))
            end
            row.save! if row.changed?
          end
        end
      end

      # The languages in which a line has no words of its own, a person's word aside.
      def untranslated_lines
        PreparedVersionLine::LANGUAGES.keys.select do |language|
          line_rows.any? { |row| row.translation(language).nil? && !row.locked?(PreparedVersionLine.field_of(language)) }
        end
      end

      def incomplete(languages, untranslated)
        said = []
        said << "Incomplete: #{languages.join(', ')}." if languages.any?
        said << untranslated_detail(untranslated) if untranslated.any?
        said.any? ? [ reason("translation_incomplete", said.join(" ")) ] : []
      end

      def untranslated_detail(languages)
        labels = lines.map(&:first)
        "What #{labels.to_sentence} #{labels.one? ? 'stands' : 'stand'} for has no usable #{languages.map { |code| PreparedVersionLine::LANGUAGES.fetch(code) }.to_sentence} translation: " \
          "the English words stand there. Write them under \"What the letters stand for\", or accept the finding."
      end

      def store(translations, **parts)
        prepared.prepare("model", translations: translations)
        prepared.save!
        outcome(**parts)
      end
    end
  end
end
