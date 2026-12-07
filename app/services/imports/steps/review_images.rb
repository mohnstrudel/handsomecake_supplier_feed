module Imports
  module Steps
    # The content review of the whole gallery (Ai::Tasks::ReviewGallery) and
    # its outcome per image, kept with the prepared product. Only images
    # that come out as "approved" are ever analysed, shown or handed on.
    class ReviewImages < Base
      step "image_review"
      requires "eligibility"

      # What the shop does not sell at all, whatever the rest of the gallery
      # shows. An image that merely shows too much is left out instead.
      PRODUCT_EXCLUSIONS = %w[explicit_sexual_act tentacle_sexual_act sexualised_minor].freeze

      def input
        { "images" => product.images.map { |image| [ image.image_key, image.original_url, image.content_hash ] } }
      end

      def call
        images = product.images.to_a
        if images.empty?
          prepared.images.destroy_all
          return outcome(review: [ reason("no_images", "The listing has no image.") ])
        end

        context.require_model!
        verdicts = Ai::Tasks::ReviewGallery.new(client: context.client, workspace: context.workspace).call(product, images: images).verdicts
        store(verdicts)
        report(verdicts)
      end

      private

      def store(verdicts)
        reviews = ImageReview.by(
          provider: Ai::PROVIDER, model: FeedSettings.ai_vision_model,
          prompt_version: Ai::Prompts::ContentReview::VERSION, rules_version: Ai::ContentRules::VERSION
        ).where(sha256: verdicts.filter_map(&:sha256)).index_by(&:sha256)

        PreparedImage.transaction do
          verdicts.each_with_index do |verdict, position|
            row = prepared.images.detect { |image| image.product_image_id == verdict.image.id } || prepared.images.build(product_image: verdict.image)
            row.position = position
            row.record_review(sha256: verdict.sha256, status: verdict.status, reasons: verdict.reasons, note: verdict.note, image_review: reviews[verdict.sha256])
            row.save!
          end
          prepared.images.where.not(product_image_id: verdicts.map { |verdict| verdict.image.id }).destroy_all
        end
        prepared.images.reset
      end

      def report(verdicts)
        total = verdicts.size
        counts = verdicts.map(&:status).tally
        forbidden = verdicts.flat_map(&:reasons) & PRODUCT_EXCLUSIONS

        # What a person still has to decide about the images follows from how
        # they stand now (Imports::State), not from this report: a decision
        # about an image needs no new review.
        notes = counts["excluded"].to_i.positive? ? [ reason("images_excluded", "The content review left out #{counts['excluded']} of #{total} images.") ] : []

        outcome(
          details: { "images" => total }.merge(counts), notes: notes,
          exclusion: forbidden.any? ? [ reason("explicit_content", forbidden.uniq.join(", ")) ] : []
        )
      end
    end
  end
end
