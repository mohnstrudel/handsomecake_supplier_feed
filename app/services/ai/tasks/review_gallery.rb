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
    # review or a person found, and none of it may leave an approval on a
    # file nobody reviewed. Two rules, each checked for every pair of a
    # stored verdict and what a run finds
    # (spec/services/imports/standing_verdict_spec.rb):
    #
    # 1. Nothing gets milder without proof. A run replaces a verdict only
    #    by one that is as strict or stricter (#strictness), unless the
    #    picture is proven to be another (Images::ReviewedFile.another?:
    #    at the reviewed address, both hashes of the origin known and
    #    different), which is reviewed as a new picture. Another rendition
    #    of the picture, other bytes, a second answer of a model and a
    #    failed download prove nothing.
    # 2. Nothing is approved whose bytes were not reviewed, or of which no
    #    file is in hand while the listing says that it changed. An
    #    approved image is looked at again whenever its file is not known
    #    to be the reviewed one. Where its file cannot be fetched, the
    #    approval stands only if the image is at the reviewed address and
    #    the listing's hash has not become another
    #    (Images::ReviewedFile.unchanged?); where a file arrives that
    #    cannot be read, only if it is the reviewed file as well.
    #    Otherwise the image is a person's case, as an image without a
    #    verdict is.
    #
    # In detail:
    #
    # * A verdict that holds the image back (excluded, undecided, or left
    #   out by a person) stands through everything but the proof. Its file
    #   is fetched only where something could tell the reviewed file (the
    #   origin's hash, or the reviewed bytes at the last download) and
    #   there is something to learn: a proof, the address it is at now, or
    #   the word of a model, a prompt or rules that have not judged it.
    # * A file that is the reviewed one (the same bytes, or the file the
    #   origin names by the hash it stated then) keeps the hash it was
    #   reviewed under: the same picture is not paid for twice, and nothing
    #   keyed by the hash moves. The address it arrived at is kept with the
    #   verdict, also where the verdict stands as it was (Verdict#placed).
    # * The strictest verdict the product has of a file applies to every
    #   image of the gallery with these bytes (source :joined).
    #
    # The model names what it sees; which status follows is decided here.
    # Only "approved" images are ever handed on. Verdicts are stored per file
    # in image_reviews, never on the supplier's image rows.
    class ReviewGallery
      SINGLE_IMAGE_SIDE = 1_536
      # Reasons the application writes where no file could be judged.
      NOT_SEEN = %w[download_failed unreadable_image].freeze
      # Sources of a verdict that stands as the product has it.
      AS_IT_WAS = %i[kept not_fetched].freeze

      # origin_hash: the hash the origin stated for the reviewed file, where
      # the verdict was stored with one (PreparedImage#verdict).
      # placed: the verdict is of the file at the image's present address:
      # it arrived in this run, or it is the first verdict the product has
      # of the image. The address and the hashes stated for the file there
      # are kept with it. Not so for a verdict of an image the product had
      # one of, while its file was not in hand: the row keeps what it knows.
      Verdict = Data.define(:image, :sha256, :status, :reasons, :note, :basis, :decided_by, :source, :origin_hash, :placed) do
        def initialize(origin_hash: nil, placed: true, **rest) = super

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

      # The reviews that count for files looked at now: those of the present model, prompt and rules.
      def self.reviews(model = FeedSettings.ai_vision_model)
        ImageReview.by(provider: Ai::PROVIDER, model: model, prompt_version: Prompts::ContentReview::VERSION, rules_version: ContentRules::VERSION)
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
        @seen = []
        verdicts = {}
        pending = []
        had = {}
        first_with = {}
        duplicates = []

        images.each do |image|
          entry = nil
          stored = had[image.id] = verdict_of(reviewed[image.id])
          verdict =
            if stored
              served(image, stored) unless fetch?(stored, image)
            elsif !unknown?(reviewed[image.id])
              known_verdict(image, image.sha256)
            end
          verdict ||=
            begin
              entry = @workspace.fetch(image)
              @workspace.readable!(entry)
              settle(image, entry, stored)
            rescue Http::BlockedError, Http::RobotsDisallowedError
              # A refusal is not a broken file. The host is not asked for the
              # next image: the review ends here and the refusal is reported.
              raise
            rescue Http::Error, Images::NotAnImageError => e
              not_fetched(image, stored, "download_failed", e)
            rescue Images::Error => e
              # The file arrived, where the workspace has it: what it is counts.
              not_fetched(image, stored, "unreadable_image", e, arrived: @workspace.fetched(image))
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

        strictest = strictest_of(had.values.compact)
        Result.new(verdicts: images.map { |image| as_its_siblings(no_less_strict(verdicts.fetch(image.id), had[image.id]), strictest) })
      end

      private

      def reviews = self.class.reviews(@model)

      def known_verdict(image, sha256)
        review = sha256 && reviews.find_by(sha256: sha256) or return nil

        Verdict.new(
          image: image, sha256: sha256, status: review.status, reasons: review.reasons, note: review.note,
          basis: review.basis, decided_by: review.decided_by_model, source: :cache
        )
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

      # A row that says that the file at the address could not be had: an
      # approval may have ended there because something said that the file
      # changed (#not_fetched). The listing's last download is then no word
      # about what is there: the file is fetched.
      def unknown?(row) = row.present? && row.reasons.intersect?(NOT_SEEN)

      # Excluded or undecided by the review and not approved by a person, or
      # left out by a person.
      def held_back?(stored) = stored.status != "approved"

      # Whether the file is asked for. An approved image: unless its file is
      # the one the last download delivered, nothing says that it changed
      # since its review (the reviewed address, and a hash of the listing
      # that is not another), and the verdict names the origin's hash, so
      # that other bytes of it will be recognised by the steps that show
      # it. A verdict that holds the image back: only where something could
      # tell the reviewed file (the origin's hash, or the reviewed bytes at
      # the last download), and not where nothing is to be learnt: a review
      # of the present model, prompt and rules has the file, the last
      # download delivered it, and nothing says that it changed.
      def fetch?(stored, image)
        named = stored.sha256.present? && stored.origin_hash.present?
        last = stored.sha256.present? && image.sha256 == stored.sha256
        known = last && Images::ReviewedFile.unchanged?(stored, image)
        return !(named && known) unless held_back?(stored)

        (named || last) && !(known && reviews.exists?(sha256: stored.sha256))
      end

      # Without a download: what holds the image back stands as it is; an
      # approved image has the verdict the present review of its file
      # gives, and where there is none (nil) its file is fetched after all,
      # to be judged.
      def served(image, stored)
        held_back?(stored) ? kept(image, stored) : known_verdict(image, stored.sha256)&.with(placed: false)
      end

      # With the file as it arrived; nil where the model has to look at it.
      # The reviewed file is judged under the hash it was reviewed under,
      # at whatever address it arrives. A file proven to be another picture
      # is judged as a new one. Of what is neither, a verdict that holds
      # the image back takes no notice, and an approved image is judged as
      # a file nobody reviewed.
      def settle(image, entry, stored)
        if stored && Images::ReviewedFile.same?(stored, entry)
          @names[image.id] = stored.sha256
          @seen << image.id
        elsif stored && Images::ReviewedFile.another?(stored, entry, image)
          @others << image.id
        elsif stored && held_back?(stored)
          return kept(image, stored)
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
      #
      # A reason that excludes the product does so in whatever status the
      # image is (Imports::Steps::ReviewImages#report), also where a person
      # approved the image: it is measured by itself and never dropped, by
      # a stricter status of the image least of all.
      def no_less_strict(verdict, stored)
        return verdict if stored.nil? || AS_IT_WAS.include?(verdict.source) || @others.include?(verdict.image.id)

        same = verdict.sha256 == stored.sha256
        before = same || forbidden(stored.reasons).any? ? stored.reviewed_status : stored.status
        joined = join(verdict, before, stored.reasons, stored.note)
        same && joined.status == stored.reviewed_status && joined.reasons == stored.reasons && joined != verdict ? kept(verdict.image, stored) : joined
      end

      # The stricter of the verdict and another one, with the reasons of
      # both that exclude the product. The verdict itself where the other
      # adds nothing; otherwise it is no review's alone (source :joined).
      def join(verdict, status, reasons, note)
        stricter = strictness(verdict.status, verdict.reasons) >= strictness(status, reasons)
        return verdict if stricter && (forbidden(reasons) - verdict.reasons).empty?

        found = stricter ? { reasons: verdict.reasons | forbidden(reasons) } : { status: status, reasons: reasons | forbidden(verdict.reasons), note: note }
        verdict.with(**found, basis: nil, decided_by: nil, source: :joined)
      end

      def forbidden(reasons) = reasons & ContentRules::PRODUCT_EXCLUSIONS

      # How much a verdict holds back: approved; a person decides; a person
      # can only leave it out; left out; the product is left out with it.
      def strictness(status, reasons)
        case status
        when "approved" then 0
        when "manual_review" then reasons.intersect?(PreparedImage::NEVER_APPROVED) ? 2 : 1
        else reasons.intersect?(ContentRules::PRODUCT_EXCLUSIONS) ? 4 : 3
        end
      end

      # The strictest verdict the product has of each file, as the review
      # found it, with every reason any of its images has that excludes the
      # product: { SHA-256 => [status, reasons, note] }. A person's decision
      # is about one image of the gallery and stays there.
      def strictest_of(stored)
        stored.select { |row| row.sha256.present? }.group_by(&:sha256).transform_values do |rows|
          row = rows.max_by { |one| strictness(one.reviewed_status, one.reasons) }
          [ row.reviewed_status, row.reasons | rows.flat_map { |one| forbidden(one.reasons) }, row.note ]
        end
      end

      # One file, one verdict in a gallery: an image whose file the product
      # has a stricter verdict of, under another image, gets that one. New
      # rules that approve a file do not approve it for a second image
      # while the first stays excluded.
      def as_its_siblings(verdict, strictest)
        found = strictest[verdict.sha256]
        found ? join(verdict, *found) : verdict
      end

      def name_of(entry) = @names.fetch(entry.image.id, entry.sha256)

      # The verdict the product has, as it is: nothing of it is recorded
      # again. Where the reviewed file arrived in this run, the address it
      # arrived at is (placed).
      def kept(image, stored, source: :kept)
        Verdict.new(
          image: image, sha256: stored.sha256, status: stored.reviewed_status, reasons: stored.reasons, note: stored.note,
          basis: nil, decided_by: nil, source: source, origin_hash: stored.origin_hash, placed: @seen.include?(image.id)
        )
      end

      # No file to judge: the download failed, or what arrived cannot be
      # read (arrived). That is no finding about a picture. A verdict that
      # holds the image back stands. An approval stands only where nothing
      # says that the file changed: the reviewed address and a hash of the
      # listing that is not another, and, where a file arrived, that it is
      # the reviewed one. Otherwise nobody reviewed what the address has
      # now: the image is a person's case, as one without a verdict is, and
      # not a reason to fail the whole gallery. A person's approval of the
      # bytes reviewed before does not carry over to it.
      def not_fetched(image, stored, reason, error, arrived: nil)
        return unseen(image, image.sha256, reason, error) unless stored
        return kept(image, stored, source: :not_fetched) if held_back?(stored)

        stands = Images::ReviewedFile.unchanged?(stored, image) && (arrived.nil? || Images::ReviewedFile.same?(stored, arrived))
        stands ? kept(image, stored, source: :not_fetched) : unseen(image, nil, reason, error)
      end

      def unseen(image, sha256, reason, error)
        Verdict.new(
          image: image, sha256: sha256, status: "manual_review", reasons: [ reason ], note: error.message.truncate(200),
          basis: nil, decided_by: nil, source: :error, placed: false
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
