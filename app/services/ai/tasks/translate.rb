module Ai
  module Tasks
    # The description in the shop's other languages. A translation counts
    # as complete only if every part of the English text has its
    # counterpart; that is checked here.
    class Translate
      Result = Data.define(:translations, :incomplete, :refusal, :cached) do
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
      def call(product, copy:)
        result = @client.call(Prompts::Translation.request(copy, model: @model), product: product)
        return Result.new(translations: nil, incomplete: [], refusal: result.refusal, cached: result.cached?) if result.refused?

        translations = Prompts::Translation::LANGUAGES.keys.index_with { |language| tidy(result.output[language]) }
        incomplete = translations.reject { |_language, text| complete?(text, copy) }.keys
        Result.new(translations: translations, incomplete: incomplete, refusal: nil, cached: result.cached?)
      end

      private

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
