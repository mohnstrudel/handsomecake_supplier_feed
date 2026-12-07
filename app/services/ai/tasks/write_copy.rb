module Ai
  module Tasks
    # The English description of a product. The model writes; whether the
    # text has the required length is counted here.
    class WriteCopy
      Result = Data.define(:copy, :word_count, :refusal, :cached) do
        def refused? = !refusal.nil?
        def within_length? = !word_count.nil? && Prompts::ProductCopy::WORDS.cover?(word_count)
      end

      def initialize(client:, model: FeedSettings.ai_content_model)
        @client = client
        @model = model
      end

      # analysis: the output of Ai::Tasks::AnalyzeProduct.
      def call(product, analysis:)
        result = @client.call(Prompts::ProductCopy.request(product, facts: facts(product, analysis), model: @model), product: product)
        return Result.new(copy: nil, word_count: nil, refusal: result.refusal, cached: result.cached?) if result.refused?

        copy = {
          "heading" => result.output["heading"].to_s.squish,
          "paragraph" => result.output["paragraph"].to_s.squish,
          "features" => Array(result.output["features"]).filter_map { |feature| feature.to_s.squish.presence }.first(Prompts::ProductCopy::MAX_FEATURES)
        }
        Result.new(copy: copy, word_count: copy["paragraph"].split.size, refusal: nil, cached: result.cached?)
      end

      private

      # Names the model was not sure of are not written about.
      def facts(product, analysis)
        sure = ->(confidence) { confidence != "low" }
        {
          "Franchise" => (analysis["franchise"] if sure.call(analysis["franchise_confidence"])),
          "Characters" => Array(analysis["characters"]).select { |character| sure.call(character["confidence"]) }.map { |character| character["name"] },
          "Studio" => product.studio,
          "What the photos show" => analysis["visual_summary"],
          "Features" => Array(analysis["features"])
        }
      end
    end
  end
end
