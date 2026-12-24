module Ai
  module Tasks
    # The description in the shop's other languages. A translation counts
    # as complete only if every part of the English text has its
    # counterpart; that is checked here.
    #
    # lines: the version lines that are words and no names, [[label, text], …]
    # (#117; Imports::Steps::TranslateDescription says which), asked for with
    # the description in the same call. A language's lines count only where
    # code finds nothing against any of them (#lines): one that fails leaves
    # that language without, whatever became of its description.
    class Translate
      # A word that is no word of the other languages.
      ENGLISH = /\b(?:with|without|and)\b/i

      # lines: { language => { label => its translation } }, only the
      # languages whose lines passed. A result without lines asked for has none.
      Result = Data.define(:translations, :incomplete, :refusal, :cached, :lines) do
        def initialize(lines: {}, **) = super
        def refused? = !refusal.nil?
        def complete? = !translations.nil? && incomplete.empty?
      end

      # model: the one that writes the descriptions, unless another is given:
      # AI_CONTENT_MODEL, or the model chosen on the page of the description
      # prompt (DescriptionInstruction). Its prompt is not edited there.
      def initialize(client:, model: DescriptionInstruction.model_in_use)
        @client = client
        @model = model
      end

      # copy: { "heading", "paragraph", "features" } from Ai::Tasks::WriteCopy.
      # names: Imports::LineNames of the product, where lines are sent.
      def call(product, copy:, lines: [], names: nil)
        result = @client.call(Prompts::Translation.request(copy, model: @model, lines: lines), product: product)
        return Result.new(translations: nil, incomplete: [], refusal: result.refusal, cached: result.cached?) if result.refused?

        translations = Prompts::Translation::LANGUAGES.keys.index_with { |language| tidy(result.output[language]) }
        incomplete = translations.reject { |_language, text| complete?(text, copy) }.keys
        Result.new(translations: translations, incomplete: incomplete, refusal: nil, cached: result.cached?, lines: lines_of(result.output, lines, names))
      end

      private

      # Each line is answered under its label: exactly the labels that were
      # sent, each once.
      def lines_of(output, lines, names)
        return {} if lines.empty?

        Prompts::Translation::LANGUAGES.keys.filter_map do |language|
          said = said_in(output[language])
          next unless said && said.map(&:first).sort == lines.map(&:first).sort

          said = said.to_h
          [ language, said ] if apart?(lines, said) && lines.all? { |label, line| passes?(line, said[label], names) }
        end.to_h
      end

      def said_in(answer)
        entries = answer["lines"] if answer.is_a?(Hash)
        return nil unless entries.is_a?(Array) && entries.all?(Hash)

        entries.map { |entry| [ entry["label"].to_s.squish, entry["text"].to_s.squish ] }
      end

      # Two lines have the same words only where their English lines do.
      def apart?(lines, said)
        lines.group_by { |label, _line| said[label].downcase }.values.all? { |same| same.map { |_label, line| line.downcase }.uniq.one? }
      end

      # A translated line has a letter, is short, names no price (Ai::MoneyAmounts, and a
      # currency word beside a number, as in the supplier's own lines), has
      # the numbers of the English line in the same digits, no fewer and no
      # others, keeps every name that surely stands in it, and is not the
      # English line itself where that has a word only English has.
      def passes?(line, text, names)
        text.match?(/\p{L}/) && text.size <= Prompts::Translation::LINE_LIMIT && MoneyAmounts.find(text).empty? && !text.match?(Imports::ListingDescription::CURRENCY) &&
          text.scan(/\d+/).sort == line.scan(/\d+/).sort && (names.nil? || names.kept?(line, text)) && !(text.casecmp?(line) && line.match?(ENGLISH))
      end

      def tidy(text)
        text = {} unless text.is_a?(Hash)
        {
          "heading" => text["heading"].to_s.squish, "paragraph" => text["paragraph"].to_s.squish,
          "features" => Array(text["features"]).map { |feature| feature.to_s.squish }
        }
      end

      def complete?(text, copy)
        text["heading"].present? && text["paragraph"].present? &&
          text["features"].size == Array(copy["features"]).size && text["features"].all?(&:present?)
      end
    end
  end
end
