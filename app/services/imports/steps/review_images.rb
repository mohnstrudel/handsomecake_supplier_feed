module Imports
  module Steps
    # The content review of the whole gallery (Ai::Tasks::ReviewGallery) and
    # its outcome per image, kept with the prepared product. Only images
    # that come out as "approved" are ever analysed, shown or handed on.
    class ReviewImages < Base
      step "image_review"
      requires "eligibility"

      PRODUCT_EXCLUSIONS = Ai::ContentRules::PRODUCT_EXCLUSIONS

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
        verdicts = Ai::Tasks::ReviewGallery.new(client: context.client, workspace: context.workspace)
                                           .call(product, images: images, reviewed: prepared.images.index_by(&:product_image_id)).verdicts
        store(verdicts)
        report(verdicts)
      end

      private

      def store(verdicts)
        reviews = ImageReview.by(
          provider: Ai::PROVIDER, model: FeedSettings.ai_vision_model,
          prompt_version: Ai::Prompts::ContentReview::VERSION, rules_version: Ai::ContentRules::VERSION
        ).where(sha256: verdicts.filter_map(&:sha256)).index_by(&:sha256)
        prints = fingerprints(verdicts)
        known = known_fingerprints(verdicts.filter_map(&:sha256).uniq - prints.values.map(&:first))

        PreparedImage.transaction do
          rows = verdicts.each_with_index.map do |verdict, position|
            row = prepared.images.detect { |image| image.product_image_id == verdict.image.id } || prepared.images.build(product_image: verdict.image)
            row.position = position
            # A verdict taken from another image of the gallery is no review's of this row.
            record(row, verdict, (reviews[verdict.sha256] unless verdict.source == :sibling))
            sha256, print = prints[verdict.image.id]
            row.visual_hash = print if print && sha256 == row.sha256
            row.visual_hash ||= known[row.sha256] if row.sha256
            row
          end
          untold = Images::ReviewedFile.shared(rows.map { |row| [ row.sha256, row.origin_hash ] })
          rows.each do |row|
            # One hash for two files of the listing names neither.
            row.origin_hash = nil if untold.include?(row.origin_hash)
            row.save!
          end
          prepared.images.where.not(product_image_id: verdicts.map { |verdict| verdict.image.id }).destroy_all
        end
        prepared.images.reset
      end

      # A verdict the review let stand is the row as it is: nothing of it
      # is written again, a person's decision least of all. Where the
      # reviewed file arrived in this run, the row learns where: the
      # address, and the hashes stated for the file there.
      def record(row, verdict, image_review)
        image = verdict.image
        place = { reviewed_url: image.original_url, listed_hash: Images::ReviewedFile.origin_hash(image.content_hash) } if verdict.placed
        if Ai::Tasks::ReviewGallery::AS_IT_WAS.include?(verdict.source)
          row.seen_at(origin_hash: origin_hash(verdict), **place) if place
          return
        end

        row.record_review(
          sha256: verdict.sha256, status: verdict.status, reasons: verdict.reasons, note: verdict.note, image_review: image_review,
          origin_hash: origin_hash(verdict), **place.to_h
        )
      end

      # The hash the origin states for the reviewed file (#120;
      # Images::ReviewedFile), kept with its verdict: that of the response
      # which delivered the file this run looked at. The listing's
      # content_hash is no substitute: it is read at most every
      # IMAGE_CHECK_TTL and may be of a file the supplier has replaced
      # since. Without one the row keeps the hash it has while its file is
      # the same (PreparedImage#record_review); nil where nothing is known,
      # and then the bytes decide alone. Nothing is stated for an image
      # whose file could not be fetched or read, nor for a verdict that
      # stands while another file arrived: the response was not of its
      # file.
      def origin_hash(verdict)
        return nil if verdict.source == :error || !verdict.placed

        context.workspace.fetched(verdict.image)&.origin_hash
      end

      # The visual fingerprint of every file this run fetched (owner,
      # 2026-12-13: every image the content review handles), worked out
      # before the transaction from the file the review fetched anyway: no
      # further request. { image ID => [SHA-256, fingerprint as text] }. A
      # file the review saw before was not fetched again and gets none here;
      # a file libvips cannot read has none.
      def fingerprints(verdicts)
        verdicts.each_with_object({}) do |verdict, prints|
          entry = context.workspace.fetched(verdict.image)
          next unless entry && verdict.sha256.present? && entry.sha256 == verdict.sha256

          print = context.workspace.fingerprint(entry)
          prints[verdict.image.id] = [ entry.sha256, print.to_s ] if print
        end
      end

      # A fingerprint another row has for the same bytes: { SHA-256 => text }.
      def known_fingerprints(sha256s)
        return {} if sha256s.empty?

        PreparedImage.where(sha256: sha256s).where.not(visual_hash: nil).pluck(:sha256, :visual_hash)
                     .select { |_, text| Images::Fingerprint.parse(text)&.current? }.to_h
      end

      def report(verdicts)
        total = verdicts.size
        counts = verdicts.map(&:status).tally
        forbidden = verdicts.flat_map(&:reasons) & PRODUCT_EXCLUSIONS

        # What a person still has to decide about the images follows from how
        # they stand now (Imports::State), not from this report: a decision
        # about an image needs no new review.
        notes = counts["excluded"].to_i.positive? ? [ reason("images_excluded", "The content review left out #{counts['excluded']} of #{total} images.") ] : []
        # No finding: the verdicts of these images stand as they were.
        missed = verdicts.count { |verdict| verdict.source == :not_fetched }
        notes << reason("images_not_fetched", "#{missed} of #{total} images could not be fetched or read now: their verdicts stand as they were.") if missed.positive?

        outcome(
          details: { "images" => total }.merge(counts), notes: notes,
          exclusion: forbidden.any? ? [ reason("explicit_content", forbidden.uniq.join(", ")) ] : []
        )
      end
    end
  end
end
