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
            row.update!(
              position: position, sha256: verdict.sha256, status: verdict.status, reasons: verdict.reasons, note: verdict.note,
              image_review: reviews[verdict.sha256]
            )
          end
          prepared.images.where.not(product_image_id: verdicts.map { |verdict| verdict.image.id }).destroy_all
        end
        prepared.images.reset
      end

      def report(verdicts)
        total = verdicts.size
        counts = verdicts.map(&:status).tally
        forbidden = verdicts.flat_map(&:reasons) & PRODUCT_EXCLUSIONS

        review = []
        review << reason("no_approved_image", "None of the #{total} images passed the content review.") if counts["approved"].to_i.zero?
        review << reason("images_need_review", "#{counts['manual_review']} of #{total} images need a person's decision.") if counts["manual_review"].to_i.positive?
        notes = counts["excluded"].to_i.positive? ? [ reason("images_excluded", "#{counts['excluded']} of #{total} images are left out.") ] : []

        outcome(
          details: { "images" => total }.merge(counts), review: review, notes: notes,
          exclusion: forbidden.any? ? [ reason("explicit_content", forbidden.uniq.join(", ")) ] : []
        )
      end
    end
  end
end
