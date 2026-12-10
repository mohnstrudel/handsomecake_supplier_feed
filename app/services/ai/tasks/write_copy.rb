module Ai
  module Tasks
    # The English description of a product. The model writes; whether the
    # text has the required length is counted here, against the numbers of
    # the wording the instructions were made of, and whether it names a
    # money amount is looked for here (Ai::MoneyAmounts), whatever the
    # rules of the wording say.
    class WriteCopy
      # money_amounts: [[where, amount], ...]; empty without a text.
      Result = Data.define(:copy, :word_count, :refusal, :cached, :wording, :money_amounts) do
        def refused? = !refusal.nil?
        def within_length? = !word_count.nil? && wording.words.cover?(word_count)
      end

      # wording: the text in use unless another is given; a person may have
      # saved one (DescriptionInstruction).
      def initialize(client:, model: FeedSettings.ai_content_model, wording: DescriptionInstruction.wording_in_use)
        @client = client
        @model = model
        @wording = wording
      end

      # analysis: the output of Ai::Tasks::AnalyzeProduct.
      def call(product, analysis:)
        request = Prompts::ProductCopy.request(product, facts: facts(product, analysis), model: @model, wording: @wording)
        result = @client.call(request, product: product)
        if result.refused?
          return Result.new(copy: nil, word_count: nil, refusal: result.refusal, cached: result.cached?, wording: @wording, money_amounts: [])
        end

        copy = {
          "heading" => result.output["heading"].to_s.squish,
          "paragraph" => result.output["paragraph"].to_s.squish,
          "features" => Array(result.output["features"]).filter_map { |feature| feature.to_s.squish.presence }.first(@wording.max_features)
        }
        Result.new(
          copy: copy, word_count: copy["paragraph"].split.size, refusal: nil, cached: result.cached?, wording: @wording,
          money_amounts: MoneyAmounts.in_copy(copy)
        )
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
