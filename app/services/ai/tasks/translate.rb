module Ai
  module Tasks
    # The description in the shop's other languages. A translation counts
    # as complete only if every part of the English text has its
    # counterpart; that is checked here.
    #
    # lines: the texts of the version lines that are words and no names
    # (#117; Imports::Steps::TranslateDescription says which), asked for with
    # the description in the same call. A language's lines count only where
    # code finds nothing against any of them (#lines): one that fails leaves
    # that language without, whatever became of its description.
    class Translate
      # lines: { language => { English line => its translation } }, only the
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

      def lines_of(output, lines, names)
        return {} if lines.empty?

        Prompts::Translation::LANGUAGES.keys.filter_map do |language|
          answer = output[language]
          said = Array(answer.is_a?(Hash) ? answer["lines"] : nil).map { |line| line.to_s.squish }
          [ language, lines.zip(said).to_h ] if said.size == lines.size && said.map(&:downcase).uniq.size == said.size && lines.zip(said).all? { |line, text| passes?(line, text, names) }
        end.to_h
      end

      # A translated line is short, names no price (Ai::MoneyAmounts, and a
      # currency word beside a number, as in the supplier's own lines),
      # invents no number and keeps every name the English line has.
      def passes?(line, text, names)
        text.present? && text.size <= Prompts::Translation::LINE_LIMIT && MoneyAmounts.find(text).empty? && !text.match?(Imports::ListingDescription::CURRENCY) &&
          (text.scan(/\d+/) - line.scan(/\d+/)).empty? && (names.nil? || names.kept?(line, text))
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
