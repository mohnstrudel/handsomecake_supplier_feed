module Ai
  module Tasks
    # Stage A of the image check: the content review of a whole gallery.
    #
    #   result = Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace).call(product)
    #   result.approved   # the images that may be shown, in gallery order
    #
    # Per image, in this order:
    # 1. An image whose file was reviewed before (same SHA-256, model, prompt
    #    and rules) keeps its verdict: no download, no call. Not where the
    #    product has a verdict of the image (reviewed:) and the last
    #    download delivered another file than that verdict is of, or the
    #    verdict keeps no hash of the origin: then the file is fetched and
    #    looked at, and the steps of the run that show it see that same
    #    file.
    # 2. The others are downloaded once. A file that is the one the
    #    product's verdict is of (Images::ReviewedFile: the same bytes, or
    #    the file the origin names by the hash it stated then, which the
    #    supplier's CDN has compressed again; #120) keeps that verdict and
    #    the hash it was reviewed under: the same picture is not paid for
    #    twice, and nothing that is keyed by the hash moves. The same file
    #    twice in a gallery, or in another product, is reviewed once.
    # 3. What is left goes to the model on numbered contact sheets of up to
    #    nine images.
    # 4. An image the model is not sure about is shown to it again alone and
    #    at full size, then to the fallback model. If doubt remains, a person
    #    decides: "manual_review".
    #
    # The model names what it sees; which status follows is decided here.
    # Only "approved" images are ever handed on. Verdicts are stored per file
    # in image_reviews, never on the supplier's image rows.
    class ReviewGallery
      SINGLE_IMAGE_SIDE = 1_536

      # origin_hash: the hash the origin stated for the reviewed file, where
      # the verdict was stored with one (PreparedImage#verdict).
      Verdict = Data.define(:image, :sha256, :status, :reasons, :note, :basis, :decided_by, :source, :origin_hash) do
        def initialize(origin_hash: nil, **rest) = super

        def approved? = status == "approved"
        def excluded? = status == "excluded"
        def manual_review? = status == "manual_review"
      end

      Result = Data.define(:verdicts) do
        def approved = verdicts.select(&:approved?)
        def counts = ImageReview::STATUSES.index_with { |status| verdicts.count { |verdict| verdict.status == status } }
      end

      # What the model said about one image, after the consistency check.
      Answer = Data.define(:verdict, :reasons, :note) do
        def final? = verdict != "uncertain"
      end

      def initialize(client:, workspace:, model: FeedSettings.ai_vision_model, fallback_model: FeedSettings.ai_fallback_model)
        @client = client
        @workspace = workspace
        @model = model
        @fallback_model = fallback_model
      end

      # reviewed: { image ID => what the product's verdict of that image is
      # of } (PreparedImage: sha256, origin_hash), for the images reviewed
      # before.
      def call(product, images: product.images.to_a, reviewed: {})
        @product = product
        @names = {}
        verdicts = {}
        pending = []
        first_with = {}
        duplicates = []

        images.each do |image|
          entry = nil
          before = reviewed[image.id]
          verdict = known_verdict(image, image.sha256) unless look_again?(before, image)
          verdict ||= begin
            entry = fetch(image)
            name(entry, before)
            known_verdict(image, name_of(entry))
          rescue Http::BlockedError, Http::RobotsDisallowedError
            # A refusal is not a broken file. The host is not asked for the
            # next image: the review ends here and the refusal is reported.
            raise
          rescue Http::Error, Images::NotAnImageError => e
            unreviewed(image, "download_failed", e)
          rescue Images::Error => e
            unreviewed(image, "unreadable_image", e)
          end

          if verdict
            verdicts[image.id] = verdict
          elsif first_with.key?(name_of(entry))
            duplicates << [ image, name_of(entry) ]
          else
            first_with[name_of(entry)] = image
            pending << entry
          end
        end

        review(pending).each { |entry, verdict| verdicts[entry.image.id] = verdict }
        duplicates.each do |image, sha256|
          verdicts[image.id] = verdicts.fetch(first_with.fetch(sha256).id).with(image: image, source: :duplicate)
        end

        Result.new(verdicts: images.map { |image| verdicts.fetch(image.id) })
      end

      private

      def reviews
        ImageReview.by(provider: Ai::PROVIDER, model: @model, prompt_version: Prompts::ContentReview::VERSION, rules_version: ContentRules::VERSION)
      end

      def known_verdict(image, sha256)
        review = sha256 && reviews.find_by(sha256: sha256) or return nil

        Verdict.new(
          image: image, sha256: sha256, status: review.status, reasons: review.reasons, note: review.note,
          basis: review.basis, decided_by: review.decided_by_model, source: :cache
        )
      end

      def fetch(image)
        entry = @workspace.fetch(image)
        @workspace.readable!(entry)
        entry
      end

      # Whether the hash of the image's last download says nothing about
      # the product's verdict of it: that download delivered another file
      # than the verdict is of, or the verdict keeps no hash of the origin,
      # so that other bytes of the same picture would count as another one
      # (Images::ReviewedFile). The file is fetched then.
      def look_again?(before, image)
        before&.sha256.present? && (before.sha256 != image.sha256 || before.origin_hash.blank?)
      end

      # The hash a fetched file is reviewed and stored under: the one the
      # product's verdict is of where the file is that file
      # (Images::ReviewedFile), else the hash of its bytes.
      def name(entry, before)
        @names[entry.image.id] = before.sha256 if before && Images::ReviewedFile.same?(before, entry)
      end

      def name_of(entry) = @names.fetch(entry.image.id, entry.sha256)

      # A file that cannot be fetched or read is a case for a person, not a
      # reason to fail the whole gallery.
      def unreviewed(image, reason, error)
        Verdict.new(
          image: image, sha256: image.sha256, status: "manual_review", reasons: [ reason ], note: error.message.truncate(200),
          basis: nil, decided_by: nil, source: :error
        )
      end

      # [[entry, verdict], ...] for files no review exists for yet.
      def review(pending)
        numbered = pending.each_with_index.map { |entry, index| [ index + 1, entry ] }

        numbered.each_slice(Images::ContactSheet::MAX_TILES).flat_map do |slice|
          # A sheet with one tile would show the image smaller than a single
          # image request does, for the same call.
          answers = slice.size > 1 ? ask_about_sheet(slice) : {}

          slice.map do |number, entry|
            answer, record = answers[number]
            verdict = answer&.final? ? store(entry, answer, record, basis: "contact_sheet", decided_by: @model) : look_closer(entry, number, answer)
            [ entry, verdict ]
          end
        end
      end

      # { number => [Answer, AiRequest] } for the tiles the model answered.
      def ask_about_sheet(slice)
        sheet = @workspace.contact_sheet(slice.to_h)
        result = @client.call(Prompts::ContentReview.for_sheet(sheet, model: @model), product: @product)
        answers(result).slice(*sheet.numbers).transform_values { |answer| [ answer, result.record ] }
      rescue UnusableAnswerError
        # Cut off or garbled: every tile gets its closer look instead.
        {}
      end

      def look_closer(entry, number, sheet_answer)
        last = sheet_answer
        record = nil
        model = nil

        [ @model, @fallback_model ].compact.uniq.each do |candidate|
          model = candidate
          answer, record, problem = ask_about_image(entry, number, model)
          return store(entry, answer, record, basis: "single_image", decided_by: model) if answer&.final?

          last = answer || Answer.new(verdict: "uncertain", reasons: [ problem ], note: nil)
        end

        store(entry, last, record, basis: "single_image", decided_by: model)
      end

      # [Answer or nil, AiRequest or nil, why there is no answer]
      def ask_about_image(entry, number, model)
        rendition = @workspace.rendition(entry, max_side: SINGLE_IMAGE_SIDE)
        result = @client.call(Prompts::ContentReview.for_image(rendition, number: number, model: model), product: @product)
        [ answers(result)[number], result.record, result.refused? ? "model_refused" : "no_verdict" ]
      rescue UnusableAnswerError
        [ nil, nil, "no_verdict" ]
      end

      # The model's entries by image number. An entry that contradicts
      # itself counts as doubt: "approved" with a rule code, "excluded"
      # without a rule that excludes.
      def answers(result)
        return {} if result.refused?

        Array(result.output["images"]).grep(Hash).each_with_object({}) do |entry, found|
          number = entry["number"]
          next unless number.is_a?(Integer) && !found.key?(number)

          reasons = Array(entry["reasons"]).grep(String) & ContentRules::REASONS
          verdict = entry["verdict"]
          consistent = (verdict == "approved" && reasons.empty?) || (verdict == "excluded" && reasons.intersect?(ContentRules::EXCLUSIONS))
          found[number] = Answer.new(verdict: consistent ? verdict : "uncertain", reasons: reasons, note: entry["note"].presence&.truncate(300))
        end
      end

      def store(entry, answer, record, basis:, decided_by:)
        status = answer.final? ? answer.verdict : "manual_review"
        reasons = answer.reasons.presence || (status == "manual_review" ? [ "no_verdict" ] : [])
        review = reviews.create_or_find_by!(sha256: name_of(entry)) do |row|
          row.assign_attributes(status: status, reasons: reasons, note: answer.note, basis: basis, decided_by_model: decided_by, ai_request: record)
        end

        Verdict.new(
          image: entry.image, sha256: name_of(entry), status: review.status, reasons: review.reasons, note: review.note,
          basis: review.basis, decided_by: review.decided_by_model, source: :model
        )
      end
    end
  end
end
