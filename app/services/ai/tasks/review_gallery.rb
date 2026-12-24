module Ai
  module Tasks
    # Stage A of the image check: the content review of a whole gallery.
    #
    #   result = Ai::Tasks::ReviewGallery.new(client: client, workspace: workspace).call(product)
    #   result.approved   # the images that may be shown, in gallery order
    #
    # Per image, in this order:
    # 1. An image whose file was reviewed before (same SHA-256, model, prompt
    #    and rules) keeps its verdict: no download, no call.
    # 2. The others are downloaded once. The same file twice in a gallery, or
    #    in another product, is reviewed once.
    # 3. What is left goes to the model on numbered contact sheets of up to
    #    nine images.
    # 4. An image the model is not sure about is shown to it again alone and
    #    at full size, then to the fallback model. If doubt remains, a person
    #    decides: "manual_review".
    #
    # An image the product has a verdict of (reviewed:) is another matter
    # (#120; docs/AI.md, "A verdict that stands"). The supplier's CDN
    # delivers other bytes of the same picture, a model answers twice in two
    # ways, and a download fails now and then: none of that may undo what a
    # review or a person found. So a run replaces such a verdict only by one
    # that is as strict or stricter, unless the picture is proven to be
    # another (Images::ReviewedFile: both hashes of the origin known and
    # different, or another address that does not deliver the reviewed
    # file), which is reviewed as a new picture:
    #
    # * A verdict that holds the image back (excluded, undecided, or left
    #   out by a person) stands. Its file is fetched only where the answer
    #   could prove another picture, or where the reviewed file is to be
    #   judged by a model, a prompt or rules that have not seen it; a file
    #   that arrives and is neither the reviewed one nor proven another is
    #   not looked at.
    # * An approved image is looked at again whenever its file is not known
    #   to be the reviewed one: whatever comes of it is no less strict.
    # * A file that is the reviewed one (the same bytes, or the file the
    #   origin names by the hash it stated then) keeps the hash it was
    #   reviewed under: the same picture is not paid for twice, and nothing
    #   keyed by the hash moves.
    # * Whatever a run finds of a picture not proven to be another, the
    #   verdict it leaves is the stricter of the two (#strictness): a
    #   second answer of a model never lifts the first.
    # * A file that cannot be fetched or read is no finding. The verdict
    #   stands as it was (source :not_fetched), and the step says so.
    #
    # The model names what it sees; which status follows is decided here.
    # Only "approved" images are ever handed on. Verdicts are stored per file
    # in image_reviews, never on the supplier's image rows.
    class ReviewGallery
      SINGLE_IMAGE_SIDE = 1_536
      # Reasons the application writes where no file could be judged.
      NOT_SEEN = %w[download_failed unreadable_image].freeze
      # Sources of a verdict that stands as the product has it.
      STANDING = %i[kept not_fetched].freeze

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

      # reviewed: { image ID => the product's row of that image }
      # (PreparedImage), for the images it has a verdict of.
      def call(product, images: product.images.to_a, reviewed: {})
        @product = product
        @names = {}
        @others = []
        verdicts = {}
        pending = []
        had = {}
        first_with = {}
        duplicates = []

        images.each do |image|
          entry = nil
          stored = had[image.id] = verdict_of(reviewed[image.id])
          # At another address the file is asked for: only its bytes, or the
          # origin's hash, can say that it is the reviewed one all the same.
          moved = stored && Images::ReviewedFile.other_address?(stored, image)
          verdict =
            if stored
              served(image, stored) unless moved || fetch?(stored, image)
            else
              known_verdict(image, image.sha256)
            end
          verdict ||=
            begin
              entry = fetch(image)
              settle(image, entry, stored, moved)
            rescue Http::BlockedError, Http::RobotsDisallowedError
              # A refusal is not a broken file. The host is not asked for the
              # next image: the review ends here and the refusal is reported.
              raise
            rescue Http::Error, Images::NotAnImageError => e
              not_fetched(image, stored, "download_failed", e)
            rescue Images::Error => e
              not_fetched(image, stored, "unreadable_image", e)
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

        Result.new(verdicts: images.map { |image| no_less_strict(verdicts.fetch(image.id), had[image.id]) })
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

      # The product's verdict of the image, where it has one a run must
      # respect: a verdict of a file, or a person's word that the image is
      # left out, whatever the review saw of it. What the application wrote
      # because no file could be had (NOT_SEEN) is no verdict of a picture.
      def verdict_of(row)
        return nil if row.nil?
        return row if row.decision == "excluded"

        row if row.sha256.present? && !row.reasons.intersect?(NOT_SEEN)
      end

      # Excluded or undecided by the review and not approved by a person, or
      # left out by a person.
      def held_back?(stored) = stored.status != "approved"

      # Whether the file is asked for. An approved image: unless its file is
      # the one the last download delivered and the verdict names the
      # origin's hash, so that other bytes of it will be recognised by the
      # steps that show it. A verdict that holds the image back: where a
      # review of the present model, prompt and rules has its file, only
      # where an answer could prove another picture, which takes the hash
      # the origin stated for the reviewed file and a last download that
      # delivered other bytes; where none has, to have the reviewed file
      # judged again, unless nothing could tell that the file is the
      # reviewed one (no hash of the origin, and other bytes at the last
      # download).
      def fetch?(stored, image)
        named = stored.sha256.present? && stored.origin_hash.present?
        last = stored.sha256.present? && image.sha256 == stored.sha256
        return !(named && last) unless held_back?(stored)

        reviews.exists?(sha256: stored.sha256) ? named && !last : named || last
      end

      # Without a download: what holds the image back stands as it is; an
      # approved image has the verdict the present review of its file
      # gives, and where there is none (nil) its file is fetched after all,
      # to be judged.
      def served(image, stored)
        held_back?(stored) ? kept(image, stored) : known_verdict(image, stored.sha256)
      end

      # With the file as it arrived; nil where the model has to look at it.
      # The reviewed file is judged under the hash it was reviewed under,
      # at whatever address it arrives. A file that is not the reviewed one
      # is proven to be another picture by the origin's hash or by its
      # address (moved), and judged as a new one. A verdict that holds the
      # image back gives way to no other file; any other file of an
      # approved image is judged as a new one.
      def settle(image, entry, stored, moved)
        if stored
          same = Images::ReviewedFile.same?(stored, entry)
          @names[image.id] = stored.sha256 if same
          @others << image.id if !same && (moved || Images::ReviewedFile.another?(stored, entry))
          return kept(image, stored) if held_back?(stored) && !same && !@others.include?(image.id)
        end
        known_verdict(image, name_of(entry))
      end

      # The verdict a run leaves of an image the product has a verdict of:
      # never a less strict one, unless the picture is proven to be another.
      # A verdict of the same file is measured against what the review
      # found of it: a person's decision stays with the row by itself where
      # the new verdict allows it (PreparedImage#record_review). A verdict
      # of another file takes the row, and a person's decision goes with
      # the bytes: it is measured against the verdict as it counts now.
      def no_less_strict(verdict, stored)
        return verdict if stored.nil? || STANDING.include?(verdict.source) || @others.include?(verdict.image.id)

        before = verdict.sha256 == stored.sha256 ? stored.reviewed_status : stored.status
        strictness(verdict.status, verdict.reasons) < strictness(before, stored.reasons) ? kept(verdict.image, stored) : verdict
      end

      # How much a verdict holds back: approved; a person decides; a person
      # can only leave it out; left out; the product is left out with it.
      def strictness(status, reasons)
        case status
        when "approved" then 0
        when "manual_review" then reasons.intersect?(PreparedImage::NEVER_APPROVED) ? 2 : 1
        else reasons.intersect?(ContentRules::PRODUCT_EXCLUSIONS) ? 4 : 3
        end
      end

      def name_of(entry) = @names.fetch(entry.image.id, entry.sha256)

      # The verdict the product has, as it is: nothing is recorded for it.
      def kept(image, stored, source: :kept)
        Verdict.new(
          image: image, sha256: stored.sha256, status: stored.reviewed_status, reasons: stored.reasons, note: stored.note,
          basis: nil, decided_by: nil, source: source, origin_hash: stored.origin_hash
        )
      end

      # A file that cannot be fetched or read. Where the product has a
      # verdict of the image, at whatever address, it stands: a failed
      # download says nothing about a picture, and least of all that it may
      # be shown. Otherwise the image is a case for a person, not a reason
      # to fail the whole gallery.
      def not_fetched(image, stored, reason, error)
        return kept(image, stored, source: :not_fetched) if stored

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
