module Imports
  module Steps
    # What the product is, as a model sees it on the approved images
    # (Ai::Tasks::AnalyzeProduct). The answer is kept as it was given; what
    # follows from it is decided here and in the steps after this one.
    #
    # Every concern the model names is passed on as it stands
    # (model_concerns): what is none is said in the instructions, and no code
    # drops one by its text. What the model saw of the listing's versions is
    # a note (versions_in_photos), from which nothing follows (#98).
    class Analyze < Base
      step "analysis"
      requires "image_review", "successor"

      NOT_STATUES = %w[action_figure plush model_kit accessory other].freeze

      # Whether a prepared product waits for a person because of a concern of
      # the analysis: not in the shop, not excluded, and nobody accepted it.
      def self.waits_for_concern?(prepared)
        prepared.shop_product.nil? && !prepared.excluded? &&
          prepared.open_review_reasons.any? { |entry| entry["step"] == step_name && entry["code"] == "model_concerns" }
      end

      # The listing as the model reads it, its description cut: a new price
      # in the payment plan changes nothing, a changed line about the product
      # asks again.
      def input = shape(Ai::Prompts::ProductAnalysis.listing(product, description: description))

      # The input in the shape of version 2 (until #98): a record taken in it
      # holds while what it read is the same, so that a deploy makes nothing
      # due and asks no model again. Not for a product that waits for a person
      # because of a concern: it is asked once more, with version 3; its new
      # record has the present digest, so that a concern that stays is not
      # asked about a third time.
      def alternate_fingerprints
        return [] if self.class.waits_for_concern?(prepared)

        [ Fingerprint.digest(shape(Ai::Prompts::ProductAnalysis.listing_v2(product))) ]
      end

      def call
        if approved.empty?
          # Nothing may be shown to a model. The content review said why.
          prepared.update!(analysis: nil)
          return outcome(details: { "analysed" => false })
        end

        context.require_model!
        analysis = Ai::Tasks::AnalyzeProduct.new(client: context.client, workspace: context.workspace)
                                            .call(product, verdicts: prepared.images.map(&:verdict), description: description)
        if analysis.refused?
          prepared.update!(analysis: nil)
          return outcome(details: { "analysed" => false }, review: [ reason("analysis_refused", analysis.refusal.to_s.truncate(200)) ])
        end

        prepared.update!(analysis: analysis.output)
        judge(analysis.output)
      end

      private

      def shape(listing) = { "listing" => listing, "images" => Ai::Photos.chosen(prepared.images).map(&:sha256) }

      def approved = prepared.images.select(&:approved?)

      # The lines of the supplier's description code kept: no payment plan,
      # no shipping table (#100).
      def description = @description ||= ListingDescription.for(product).lines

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

        notes = output["versions_seen"].present? ? [ reason("versions_in_photos", output["versions_seen"].truncate(300)) ] : []

        outcome(details: { "analysed" => true, "product_type" => type }, review: review, exclusion: exclusion, notes: notes)
      end
    end
  end
end
