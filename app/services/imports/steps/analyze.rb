module Imports
  module Steps
    # What the product is, as a model sees it on the approved images
    # (Ai::Tasks::AnalyzeProduct). The answer is kept as it was given; what
    # follows from it is decided here and in the steps after this one.
    class Analyze < Base
      step "analysis"
      requires "image_review"

      NOT_STATUES = %w[action_figure plush model_kit accessory other].freeze

      def input
        {
          "listing" => Ai::Prompts::ProductAnalysis.listing(product),
          "images" => approved.first(Ai::Prompts::ProductAnalysis::MAX_IMAGES).map(&:sha256)
        }
      end

      def call
        if approved.empty?
          # Nothing may be shown to a model. The content review said why.
          prepared.update!(analysis: nil)
          return outcome(details: { "analysed" => false })
        end

        context.require_model!
        analysis = Ai::Tasks::AnalyzeProduct.new(client: context.client, workspace: context.workspace).call(product, verdicts: verdicts)
        if analysis.refused?
          prepared.update!(analysis: nil)
          return outcome(details: { "analysed" => false }, review: [ reason("analysis_refused", analysis.refusal.to_s.truncate(200)) ])
        end

        prepared.update!(analysis: analysis.output)
        judge(analysis.output)
      end

      private

      def approved = prepared.images.select(&:approved?)

      def verdicts
        prepared.images.map do |image|
          Ai::Tasks::ReviewGallery::Verdict.new(
            image: image.product_image, sha256: image.sha256, status: image.status, reasons: image.reasons, note: image.note,
            basis: nil, decided_by: nil, source: :stored
          )
        end
      end

      def judge(output)
        type = output["product_type"]
        sure = output["product_type_confidence"] != "low"
        review = []
        exclusion = []

        if NOT_STATUES.include?(type) && sure
          exclusion << reason("not_a_statue", "The model sees: #{type.tr('_', ' ')}.")
        elsif type != "statue" || !sure
          review << reason("product_type_unclear", "The model sees: #{type.to_s.tr('_', ' ')} (confidence #{output['product_type_confidence']}).")
        end
        concerns = Array(output["concerns"])
        review << reason("model_concerns", concerns.join(" | ").truncate(600)) if concerns.any?

        outcome(details: { "analysed" => true, "product_type" => type }, review: review, exclusion: exclusion)
      end
    end
  end
end
