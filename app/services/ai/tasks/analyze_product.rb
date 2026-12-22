module Ai
  module Tasks
    # Stage B of the image check: one look at a few representative images
    # and the supplier's listing, to say what the product is.
    #
    # Only images the content review approved are shown to the model, the
    # first few in gallery order (Ai::Photos). Their files are fetched only
    # if the question was not answered before.
    class AnalyzeProduct
      Result = Data.define(:output, :refusal, :images, :cached) do
        def refused? = !refusal.nil?
        def product_type = output&.dig("product_type")
        def franchise = output&.dig("franchise").presence
        def characters = Array(output&.dig("characters")).filter_map { |character| character["name"].to_s.strip.presence }
        def theme = output&.dig("theme").presence
      end

      def initialize(client:, workspace:, model: FeedSettings.ai_vision_model)
        @client = client
        @workspace = workspace
        @model = model
      end

      # verdicts: Ai::Tasks::ReviewGallery::Verdict. description: the lines
      # of the supplier's description code kept
      # (Imports::ListingDescription#lines). Returns nil when no image may be
      # shown: there is nothing to look at then.
      def call(product, verdicts:, description:)
        chosen = Photos.chosen(verdicts)
        return nil if chosen.empty?

        images = chosen.map { |verdict| Photos.part(verdict, workspace: @workspace) }
        request = Prompts::ProductAnalysis.request(product, images: images, model: @model, description: description)
        result = @client.call(request, product: product)
        Result.new(output: result.output && tidy(result.output), refusal: result.refusal, images: chosen.map(&:image), cached: result.cached?)
      end

      private

      def tidy(output)
        output.merge(
          "franchise" => output["franchise"].to_s.squish.presence,
          "material_stated" => output["material_stated"].to_s.squish.presence,
          "theme" => output["theme"].to_s.squish.presence,
          "characters" => Array(output["characters"]).grep(Hash).select { |character| character["name"].to_s.strip.present? }
                                                   .map { |character| character.merge("name" => character["name"].to_s.squish) },
          "features" => Array(output["features"]).filter_map { |feature| feature.to_s.squish.presence }.first(6),
          "versions_seen" => output["versions_seen"].to_s.squish.presence,
          "concerns" => Array(output["concerns"]).filter_map { |concern| concern.to_s.squish.presence }
        )
      end
    end
  end
end
