module Ai
  module Tasks
    # The model's comparison of the closed listing of a product of the shop
    # and a new listing in stock: the fallback where neither the title nor
    # the photos' fingerprints carry (owner, 2026-12-13, on #20 and #68;
    # docs/IMPORT.md, "A successor listing"). A pre-order that closed is
    # asked about in its wording, a listing that was none in the other
    # (Prompts::ListingComparison). Its answer is recorded; what follows
    # from it is decided by code (Imports::Successors::Verdict).
    #
    # The model is shown the two titles and, for each listing, the first
    # MAX_IMAGES approved photos of its prepared product, through Ai::Photos:
    # approved only, each checked against the file the content review
    # approved. Their files are fetched only if the question was not
    # answered before.
    class CompareListings
      MAX_IMAGES = Prompts::ListingComparison::MAX_IMAGES

      # result: "answered", "refused" or "unavailable" (a photo of either
      # listing is gone or changed: there was nothing to compare). photos:
      # how many photos of each listing were shown; prompt_version: the
      # wording's.
      Result = Data.define(:result, :output, :refusal, :photos, :cached, :detail, :model, :prompt_version) do
        def answered? = result == "answered"

        # What is kept on the candidate (successor_candidates.answer).
        def to_h
          base = { "result" => result, "prompt_version" => prompt_version, "model" => model, "photos" => photos, "cached" => cached }
          case result
          when "answered" then base.merge(output)
          when "refused" then base.merge("refusal" => refusal.to_s.truncate(200))
          else base.merge("detail" => detail.to_s.truncate(200))
          end
        end
      end

      def initialize(client:, workspace:, model: FeedSettings.ai_vision_model)
        @client = client
        @workspace = workspace
        @model = model
      end

      # product: the prepared product of the shop; successor: the prepared
      # product of the new listing; pre_order: whether the product's listing
      # is known as a pre-order. nil when a side has no approved photo:
      # there is nothing to compare then.
      def call(product, successor, pre_order: true)
        old_images = Photos.chosen(product.images.to_a).first(MAX_IMAGES)
        new_images = Photos.chosen(successor.images.to_a).first(MAX_IMAGES)
        return nil if old_images.empty? || new_images.empty?

        photos = { "old" => old_images.size, "new" => new_images.size }
        version = Prompts::ListingComparison.version(pre_order)
        request = Prompts::ListingComparison.request(
          former: [ product.supplier_product.original_title, parts(old_images) ],
          in_stock: [ successor.supplier_product.original_title, parts(new_images) ], model: @model, pre_order: pre_order
        )
        result = @client.call(request, product: successor.supplier_product)
        if result.refused?
          Result.new(result: "refused", output: nil, refusal: result.refusal, photos: photos, cached: result.cached?, detail: nil, model: @model, prompt_version: version)
        else
          Result.new(result: "answered", output: tidy(result.output), refusal: nil, photos: photos, cached: result.cached?, detail: nil, model: @model, prompt_version: version)
        end
      rescue Http::NotFoundError, Images::Error => e
        # A refusal by the image host (Http::BlockedError, RobotsDisallowedError)
        # is not caught: it ends the run (AGENTS.md, rule 7).
        Result.new(result: "unavailable", output: nil, refusal: nil, photos: photos, cached: false, detail: e.message, model: @model, prompt_version: version)
      end

      private

      def parts(images) = images.map { |image| Photos.part(image.verdict, workspace: @workspace) }

      # A likelihood outside 0..100 is no likelihood; no difference is dropped.
      def tidy(output)
        likelihood = output["likelihood"]
        {
          "same_statue" => (output["same_statue"] if Prompts::ListingComparison::VERDICTS.include?(output["same_statue"])),
          "likelihood" => (likelihood if likelihood.is_a?(Integer) && likelihood.between?(0, 100)),
          "differences" => Array(output["differences"]).map do |difference|
            entry = difference.is_a?(Hash) ? difference : {}
            { "aspect" => entry["aspect"].to_s, "detail" => entry["detail"].to_s.squish }
          end
        }
      end
    end
  end
end
