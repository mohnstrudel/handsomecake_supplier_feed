module Imports
  module Steps
    # Whether the new listing is the successor of a product of the shop
    # whose listing is a closed pre-order, or is gone or shown as
    # discontinued (owner, 2026-12-13, on #20 and #68; docs/IMPORT.md, "A
    # successor listing"). Right after the content review and before the
    # analysis, so that nothing is spent on describing a statue that is
    # joined.
    #
    # 1. The rule finds the candidates (Successors::Rule); their rows are
    #    created or opened again (logged on both products), and an open row
    #    the rule no longer names lapses (Successors::Lapse). This step is
    #    the only code that opens a lapsed row again (#71).
    # 2. What the titles say (Successors::Titles) and what the photos say
    #    (Successors::Evidence) is worked out for each: no request, no model.
    #    Both are stored on the row (evidence, the titles under "title").
    # 3. For at most MAX_QUESTIONS pairs that are complete, whose title and
    #    photos do not carry and where both sides have approved photos, the
    #    model compares the listings (Ai::Tasks::CompareListings), in the
    #    wording for a pre-order or for a listing that was none. Not inside a
    #    transaction, and only after context.require_model!.
    # 4. Where the verdict joins (Successors::Verdict), IMPORT_JOIN_SUCCESSORS
    #    is on and no person is at the product of the shop, the import joins
    #    by itself (Imports::Decisions#join_successor): the product is held
    #    "joined" and the walk ends.
    # 5. Otherwise the step reports a stop (successor_undecided): the
    #    preparation ends here until a person decided.
    class CompareSuccessor < Base
      step "successor"
      requires "variants", "image_review", "variant_values"

      # Pairs the model compares in one run, at most.
      MAX_QUESTIONS = 3
      # The input of a product that has no candidate: the same for all of
      # them, so that the step is not due again.
      NONE = { "candidates" => [] }.freeze

      # What the step reads: the new listing, its variants and photos, and for
      # each candidate the product of the shop, its variants and photos, what
      # the photos say (which of them other listings have included), its old
      # listing and its other successors; the pairs a person refused; and,
      # where there is a candidate, the switch. Nothing the step writes. A
      # product that cannot be a new side gets NONE without a query. The
      # titles are named here already (both listings' titles, the new
      # listing's studio and character), and so is how the old listing is
      # known (its availability and whether it is gone): nothing is added
      # for them, or every product with a candidate would be due again.
      def input
        return NONE if candidates.empty?

        {
          "listing" => [ product.id, product.supplier_id, product.availability, product.delisted?, product.studio, product.character, product.original_title ],
          "in_shop" => prepared.shop_product.present?,
          "variants" => prepared.variants.select(&:active?).map { |variant| [ variant.variant_key, variant.scale, variant.edition, variant.color ] },
          "photos" => photos(prepared),
          "candidates" => candidates.map { |candidate| candidate_input(candidate) },
          "refused" => SuccessorCandidate.where(successor_id: prepared.id, status: "refused").order(:prepared_product_id).pluck(:prepared_product_id),
          "join" => FeedSettings.import_join_successors?
        }
      end

      def call
        rows = record
        return outcome(details: { "candidates" => 0, **changed }) if candidates.empty?

        asked = ask(rows)
        verdicts = candidates.to_h { |candidate| [ candidate, verdict(candidate, rows[candidate]) ] }
        if candidates.one? && verdicts.values.first.join? && FeedSettings.import_join_successors?
          candidate = candidates.first
          join(candidate, rows[candidate], verdicts[candidate].carrier)
          return outcome(details: { "candidates" => 1, "asked" => asked, "joined" => rows[candidate].id, "carried_by" => verdicts[candidate].carrier, **changed })
        end

        verdicts.each { |candidate, verdict| rows[candidate].update!(reasons: reasons(verdict)) }
        outcome(
          details: { "candidates" => candidates.size, "asked" => asked, "carriers" => verdicts.values.map(&:carrier), **changed },
          stop: candidates.map { |candidate| reason("successor_undecided", sentence(candidate, rows[candidate], verdicts[candidate])) }
        )
      end

      private

      def candidates = @candidates ||= Successors::Rule.predecessors(prepared)

      def evidence(candidate)
        @evidence ||= {}
        @evidence[candidate.product.id] ||= Successors::Evidence.call(candidate.product, prepared)
      end

      def title(candidate)
        @titles ||= {}
        @titles[candidate.product.id] ||= Successors::Titles.call(candidate.listing, candidate.new_listing)
      end

      def successors(candidate)
        @successors ||= {}
        @successors[candidate.product.id] ||= Successors::Rule.successors(candidate.product)
      end

      def photos(side) = side.images.select { |image| image.approved? && image.sha256.present? }.map { |image| [ image.sha256, image.visual_hash ] }

      # Of a product taken in for its stock (#170) also what code reads of its
      # variants, which nobody prepared, and what a person said against the
      # pair; what the shop's pictures say is in the evidence. The input of
      # every other product has none of it.
      def candidate_input(candidate)
        old = candidate.product
        {
          "product" => [ old.id, old.studio, old.character ],
          "variants" => old.variants.map { |variant| [ variant.id, variant.variant_key, variant.status, variant.scale, variant.edition, variant.color, variant.shop_variant.present? ] },
          "photos" => photos(old),
          "evidence" => evidence(candidate).to_h,
          "listing" => [ candidate.listing.id, candidate.listing.availability, candidate.listing.delisted?, candidate.listing.original_title ],
          "successors" => successors(candidate).map { |other| other.successor.id },
          **(old.stock_only? ? { "taken_in" => { "reads" => reads(old), "against" => against(candidate) } } : {})
        }
      end

      def reads(old) = Successors::TakenIn.new(old).variants.map { |read| [ read.variant.id, read.scale, read.edition, read.color ] }

      def against(candidate)
        @against ||= {}
        @against[candidate.product.id] ||= candidate.product.stock_only? ? Successors::TakenIn.new(candidate.product).against(candidate.new_listing) : []
      end

      # The candidates' rows: created or opened again, with what the rule
      # matched and what the photos and the titles say. An open row of this
      # listing the rule no longer names lapses, for its own reason where
      # one applies (Successors::Lapse.reason), else no_longer_candidate;
      # the step's record is not made to forget its input, since the step is
      # running. A row is locked before its status is read, so that the step
      # never works on a row a decision is lapsing.
      def record
        @reopened = []
        SuccessorCandidate.transaction do
          rows = candidates.to_h do |candidate|
            row = SuccessorCandidate.find_or_initialize_by(prepared_product_id: candidate.product.id, successor_id: prepared.id)
            row.lock! if row.persisted?
            if row.new_record?
              row.status = "open"
            elsif row.lapsed?
              @reopened << [ row, row.lapse_reason ]
              row.assign_attributes(status: "open", lapse_reason: nil, lapsed_at: nil)
            end
            row.update!(
              product_id: candidate.new_listing.id, former_product_id: candidate.listing.id, basis: candidate.basis,
              evidence: evidence(candidate).to_h.merge("title" => title(candidate).to_h)
            )
            [ candidate, row ]
          end
          @lapsed = Successors::Lapse.call(
            SuccessorCandidate.where(successor_id: prepared.id).where.not(id: rows.values.map(&:id)),
            by: Successors::AUTOMATIC, cause: "step", fallback: "no_longer_candidate", rearm: false, run_key: context.run_key
          )
          @reopened.each { |row, was| log_reopening(row, was) }
          rows
        end
      end

      # A lapsed row the rule names again is open again: logged on both
      # products, with the reason it had lapsed for.
      def log_reopening(row, was)
        now = Time.current
        shared = { "candidate" => row.id, "listing" => row.product_id, "former_listing" => row.former_product_id, "run" => context.run_key, "lapsed_for" => was }.compact
        ImportDecision.create!(prepared_product_id: row.prepared_product_id, action: "reopen_successor", decided_by: Successors::AUTOMATIC,
                               details: shared.merge("successor" => row.successor_id), created_at: now)
        ImportDecision.create!(prepared_product_id: row.successor_id, action: "reopen_successor", decided_by: Successors::AUTOMATIC,
                               details: shared.merge("product" => row.prepared_product_id), created_at: now)
        EventLog.info("import.successor_reopened", candidate: row.id, prepared_product: row.prepared_product_id, successor: row.successor_id, lapsed_for: was)
      end

      # The rows this run lapsed and opened again, for the step's details.
      def changed
        { "lapsed" => @lapsed.to_a.map(&:id), "reopened" => @reopened.to_a.map { |row, _| row.id } }.reject { |_, ids| ids.empty? }
      end

      # The model compares the pairs the title and the photos do not decide:
      # complete, with approved photos on both sides, at most MAX_QUESTIONS;
      # a listing that was no pre-order in the wording for one. Never one of
      # a product taken in for its stock: it has no approved photo. Returns
      # how many it was asked about.
      def ask(rows)
        due = candidates.select do |candidate|
          !candidate.product.stock_only? && candidate.complete? && !title(candidate).carries? && evidence(candidate).carries.nil? && evidence(candidate).photos?
        end.first(MAX_QUESTIONS)
        return 0 if due.empty?

        context.require_model!
        task = Ai::Tasks::CompareListings.new(client: context.client, workspace: context.workspace)
        due.each { |candidate| rows[candidate].update!(answer: task.call(candidate.product, prepared, pre_order: candidate.pre_order?)&.to_h) }
        due.size
      end

      def verdict(candidate, row)
        Successors::Verdict.call(
          candidates: candidates.size, successors: successors(candidate).size, complete: candidate.complete?,
          evidence: evidence(candidate), answer: row.answer, title: title(candidate), pre_order: candidate.pre_order?, against: against(candidate)
        )
      end

      def reasons(verdict) = verdict.join? ? [ "switch_off" ] : verdict.reasons

      # A person is at the product of the shop, or another process works on
      # it: the next run tries again.
      def join(candidate, row, carrier)
        if Automation.person_at?(candidate.product, now: context.now)
          raise Blocked.new("successor_busy", "A person is at prepared product #{candidate.product.id}.")
        end

        Decisions.new(candidate.product, by: Successors::AUTOMATIC).join_successor(row, carried_by: carrier, run_key: context.run_key)
      rescue Busy
        raise Blocked.new("successor_busy", "Prepared product #{candidate.product.id} is being worked on.")
      end

      # How the old listing is known, as the first sentence ends.
      CLOSED_AS = {
        "pre_order" => "whose pre-order listing %<id>s closed.", "gone" => "whose listing %<id>s is gone.",
        "discontinued" => "whose listing %<id>s is shown as discontinued."
      }.freeze

      # What a person reads: the product, the evidence in its order, and
      # what kept the join from being made.
      def sentence(candidate, row, verdict)
        old = candidate.product
        [
          "May be the successor of prepared product #{old.id} (\"#{(Successors.title_of(old) || candidate.listing.original_title).to_s.truncate(120)}\"), " \
          "#{format(CLOSED_AS.fetch(candidate.known_as), id: candidate.listing.id)}",
          title_sentence(title(candidate)),
          photo_sentence(evidence(candidate)),
          answer_sentence(row.answer),
          if verdict.join?
            "It would have been joined by itself on #{Successors.carried_by_text(verdict.carrier)}, but IMPORT_JOIN_SUCCESSORS is off."
          else
            "Not joined by itself: #{verdict.reasons.map { |code| Successors.not_joined_text(code) }.join('; ')}."
          end,
          "A person decides whether it is the same statue."
        ].compact.join(" ")
      end

      def title_sentence(title)
        return "Titles: the same apart from the listing's state, the studio and the character." if title.carries?
        return "Titles: one does not name the character." unless title.differs?

        also = { "the product's listing" => title.left["old"] - title.left["new"], "the new listing" => title.left["new"] - title.left["old"] }
               .filter_map { |side, words| "#{side} also says #{words.join(' ')}" if words.any? }
        "Titles: they differ (#{also.join('; ')})."
      end

      def photo_sentence(evidence)
        counts = evidence.to_h
        old = evidence.from_shop ? "#{counts.dig('fingerprinted', 'old')} pictures of the product in the shop" : "#{counts.dig('photos', 'old')} approved of the product"
        text = "Photos: #{evidence.identical_count} identical, #{evidence.similar_count} similar (of #{old} and #{counts.dig('photos', 'new')} of the new listing)"
        text += "; #{counts['shared']} left out because other listings have them" if counts["shared"].positive?
        text += "; #{counts['shared_similar']} similar left out because other listings have one alike" if counts["shared_similar"].positive?
        text += "; the product's photos have no visual fingerprint yet" if !evidence.from_shop && counts.dig("photos", "old").positive? && counts.dig("fingerprinted", "old").zero?
        "#{text}."
      end

      def answer_sentence(answer)
        case answer && answer["result"]
        when nil then nil
        when "refused" then "The model refused to compare the listings."
        when "unavailable" then "The model could not compare them: a photo could not be had (#{answer['detail']})."
        else
          differences = Array(answer["differences"]).map { |difference| "#{difference['aspect']} (#{difference['detail']})" }
          "The model's comparison: #{answer['same_statue'] || 'no answer'}, likelihood #{answer['likelihood'] || 'none'}, " \
            "#{differences.any? ? "differences: #{differences.join(', ')}" : 'no difference'}."
        end
      end
    end
  end
end
