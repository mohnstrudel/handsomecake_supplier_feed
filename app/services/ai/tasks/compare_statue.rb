module Ai
  module Tasks
    # The model's comparison of a product of the shop with one listing beside
    # it on the page "Shop inventory" (owner, 2026-12-29, on #165;
    # docs/AI.md, "The statue comparison"): one question for one pair, asked
    # in a run a person started and nowhere else (ModelComparisonJob).
    #
    # The model is shown approved pictures only, through Ai::Photos: up to
    # three of the product and the listing's one. Its answer is tidied and
    # recorded; what follows is the code's (OlderProducts::Classes#by_model).
    class CompareStatue
      # The model and the effort the wording was measured with, before it
      # was asked about more than a sample. Constants, no setting: another
      # model gives other likelihoods, and LIKELY was read from this one's.
      MODEL = "gpt-6.1-terra".freeze
      EFFORT = "low".freeze
      MAX_IMAGES = Prompts::StatueComparison::MAX_IMAGES
      DIFFERENCES = 8
      DETAIL = 300

      # result: "answered", "refused" or "unusable" (ModelComparison::RESULTS).
      Result = Data.define(:result, :same_statue, :likelihood, :differences) do
        def initialize(result:, same_statue: nil, likelihood: nil, differences: []) = super
      end

      def initialize(client:, workspace:)
        @client = client
        @workspace = workspace
      end

      # shop: [ title, verdicts ], listing: [ title, verdict ] (ReviewGallery::Verdict), all of them approved.
      def call(shop:, listing:)
        request = Prompts::StatueComparison.request(shop: side(shop.first, shop.last.first(MAX_IMAGES)), listing: side(listing.first, [ listing.last ]), model: MODEL, reasoning_effort: EFFORT)
        result = @client.call(request)
        result.refused? ? Result.new(result: "refused") : tidy(result.output)
      rescue UnusableAnswerError
        Result.new(result: "unusable")
      end

      private

      def side(title, verdicts) = [ title, verdicts.map { |verdict| Photos.part(verdict, workspace: @workspace) } ]

      # An answer without a verdict or a likelihood of 0 to 100 is none; no difference is dropped without a trace: the last says that there are more.
      def tidy(output)
        same, likelihood = output.values_at("same_statue", "likelihood")
        return Result.new(result: "unusable") unless Prompts::StatueComparison::VERDICTS.include?(same) && likelihood.is_a?(Integer) && likelihood.between?(0, 100) && output["differences"].is_a?(Array)

        named = output["differences"].map { |entry| entry.is_a?(Hash) ? entry : {} }.map { |entry| { "aspect" => entry["aspect"].to_s.truncate(20), "detail" => entry["detail"].to_s.squish.truncate(DETAIL) } }
        Result.new(result: "answered", same_statue: same, likelihood: likelihood, differences: named.first(DIFFERENCES))
      end
    end
  end
end
