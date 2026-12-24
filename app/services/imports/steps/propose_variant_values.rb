module Imports
  module Steps
    # The edition and the colour of every variant, from the supplier's
    # option values and the shop's entries (owner, 2026-12-14;
    # docs/IMPORT.md, "Variants"; Imports::VariantProposal): code first,
    # then one question per listing to a model where code does not settle
    # the options, then code's checks. The only step that writes edition,
    # colour and the unresolved option values of a variant.
    #
    # A variant the shop has is left alone, and so is a value a person set.
    # A listing without an option value to read needs neither the shop's
    # lists nor a model: its variants are the regular edition, as always.
    #
    # It comes after the content review and waits for it only where a
    # model is to be asked, or the versions of an option are to be compared
    # in the photos: a model may be shown the listing's approved photos for
    # an option that mixes an edition with another value (owner,
    # 2026-12-14) and for an option of versions (owner, 2026-12-15, #79),
    # and nothing is asked about a product the review has not passed. The
    # question carries the lines of the supplier's description code kept
    # (owner, 2026-12-21, #96; Imports::ListingDescription). What
    # code settles by itself is written without it, so that a listing whose
    # review waits for model work has the editions the successor rule counts
    # candidates by; an option of versions none of whose variants holds an
    # edition yet is not settled by code, and gets no letter meanwhile. A
    # product the review excluded is not reached at all.
    class ProposeVariantValues < Base
      step "variant_values"
      requires "variants"

      FIELDS = %w[edition color name].freeze
      # The reasons of this step that leave a product to a person, by code.
      WAITING = %w[variant_values_missing variant_values_unconfirmed].freeze

      # The supplier's options by name and the variants by position, so
      # that nothing moves with the order a jsonb column keeps. Not part of
      # it: the time of the shop's reading, the prompt and the model, and
      # the letters and the editions of an option of versions given before
      # (they are kept, like a surcharge). The shop's lists and the photos
      # only where they are read: for a listing with an option of versions,
      # the photos a comparison would be shown and whether the review
      # succeeded, whether or not its variants hold editions already, so
      # that the input does not move with what the step wrote. The lines of
      # the supplier's description where they are read
      # (VariantProposal#reads_description?), cut: a new price in the
      # payment plan or a new shipping table changes nothing, a changed line
      # about the product asks again. For an option of versions also whether
      # a photo waits for a person's decision: once the last one is decided,
      # approved or left out, the step is due (#101).
      def input = shape(VariantProposal::VERSION, scope: true, description: true, unseen: true)

      # The input in the shape of 2026-12-14, before the photos were
      # compared (#79), and of 2026-12-15, before the description was
      # evidence (#96), each with the values read as they were then (a
      # supplier's letter no filler; #96, BB), and of 2026-12-21, before the
      # photos could name an entry (#101): a record taken in one of them
      # holds while what it read is the same, so that a deploy makes nothing
      # due and asks no model again. Where what it read changed, the step
      # runs with the present rule. Not for a product not in the shop that
      # waits for a person because of its variants: with an option of
      # versions that holds nothing it is asked once more (#101), and where
      # its description is read and leaves a line, a record older than #96
      # is still taken again (BF). And of 2026-12-23, before two options
      # that both give an edition were put together (#116), each option
      # read by itself as then: such a record holds too, also for a listing
      # #101 asked once and that still waits. One exception, by code and
      # without a model (#read_again): a product not in the shop that waits
      # for a person because of its variants is read once more where its
      # two options are now put together, and one whose record reports the
      # variants' gap although a person set the edition of every variant
      # (the gap of two options did not end for them before); the new
      # record holds the present digest.
      def alternate_fingerprints
        return [] if read_again_by_code?

        before_pair = Fingerprint.digest(shape(VariantProposal::VERSION_BEFORE_PAIR, scope: true, description: true, read: unpaired, unseen: true))
        return [ before_pair ] if asked_again_for_order?

        before_order = Fingerprint.digest(shape(VariantProposal::VERSION_BEFORE_ORDER, scope: true, description: true, read: unpaired))
        return [ before_pair, before_order ] if asked_again?

        [
          Fingerprint.digest(shape(VariantProposal::VERSION_BEFORE_SCOPE, scope: false, description: false, read: earlier)),
          Fingerprint.digest(shape(VariantProposal::VERSION_BEFORE_DESCRIPTION, scope: true, description: false, read: earlier)),
          before_order, before_pair
        ]
      end

      def call
        compare if proposal.pending_options.any?
        answer = nil
        if proposal.needs_model?
          context.require_model!
          raise Blocked, Pipeline::WAITING_FOR_REVIEW unless reviewed?
          answer = ask
        end
        result = proposal.result(answer)

        PreparedVariant.transaction do
          listed.each { |variant| write(variant, result.assignments.fetch(variant.variant_key)) }
        end
        report(result, answer)
      end

      # An open doubt outlives a run that is blocked, fails or skips the step.
      def carried_details = doubted.present? ? { "doubted" => { "variants" => doubted } } : {}

      # What #116 reads once more, by code alone, of a listing not in the
      # shop: :set where a person set the edition of every variant, no
      # model is asked and the step's record still reports the variants'
      # gap; :pair where the listing waits for a person because of its
      # variants and its two options are put together; else nil. The first
      # goes by the step's own record and not by the product's reasons,
      # which leave that gap out meanwhile (Imports::State): it must not
      # come and go with them. Also what Imports::VariantEvidence counts.
      def read_again
        return if prepared.shop_product
        return :set if gap_recorded? && set_by_a_person?

        :pair if waits_outside_shop? && proposal.paired?
      end

      # The two options would be put together but for what the variants
      # hold from an earlier run, which is not replaced (#116): for the free
      # count, which asks it of listings not in the shop.
      def pair_held? = proposal.pair_held?

      private

      # read: the proposal whose reading the shape names.
      # unseen: whether the shape names a photo nobody decided about; those
      # before #101 did not.
      def shape(rule, scope:, description:, read: proposal, unseen: false)
        data = {
          "variants" => product.variants.map { |variant| [ variant.variant_key, VariantProposal.options_of(variant) ] },
          "prepared" => prepared.variants.map { |variant| [ variant.variant_key, variant.status, variant.scale, variant.shop_variant.present? ] },
          "locked" => prepared.variants.filter_map { |variant|
            locked = (variant.locked_fields & FIELDS).sort
            [ variant.variant_key, locked.index_with { |field| variant.public_send(field) } ] if locked.any?
          },
          "rule" => rule
        }
        return data unless read.to_read?

        versions = scope && read.version_options.any?
        photos = versions ? Ai::Photos.spread(prepared.images, Ai::Prompts::VariantOptions::MAX_PHOTOS) : Ai::Photos.chosen(prepared.images)
        data.merge(
          "title" => product.original_title,
          "shop" => (VariantProposal::KINDS_IN_INPUT.index_with { |kind| values.names(kind) } if values.read?),
          **(versions || read.mixed_by_words? ? { "photos" => photos.map(&:sha256) } : {}),
          **(versions && unseen && unseen_photos? ? { "undecided" => true } : {}),
          # Where a model is to be asked the step waits for the content
          # review: the input moves once the review succeeded, so that the
          # wait is not taken up again before (Pipeline#stays_blocked?).
          **(versions || read.needs_model_by_words? ? { "reviewed" => reviewed? } : {}),
          # Two options read together are checked against the letters
          # the description gives the figures (#116): its lines are read.
          **(description && (described?(read) || (read.word_pair && description_lines.any?)) ? { "description" => description_lines.lines } : {})
        )
      end

      # The lines of the description are read and at least one is left.
      def described?(read = proposal) = read.reads_description? && description_lines.any?

      def asked_again? = described? && waits_outside_shop?
      def asked_again_for_order? = waits_outside_shop? && proposal.pending_options.any?

      def read_again_by_code? = read_again.present?

      def set_by_a_person?
        !proposal.needs_model? && proposal.pending_options.empty? && VariantCompleteness.settled?(prepared.variants)
      end

      def gap_recorded?
        prepared.steps.find_by(name: step_name)&.reasons("review").to_a.any? { |reason| reason["code"] == State::VARIANTS_GAP }
      end

      def waits_outside_shop?
        prepared.shop_product.nil? && prepared.open_review_reasons.any? { |entry| entry["step"] == step_name && WAITING.include?(entry["code"]) }
      end

      # The variants a doubt of this step nobody accepted is about, by the
      # step's own record, whatever the product's reasons show meanwhile: the
      # keys, or true for all where the record names none (one of before
      # #101). Of a doubt a person accepted only what it did not name to
      # them is left: a variant left out, or no longer listed, at the time.
      def doubted
        return @doubted if defined?(@doubted)

        record = prepared.steps.find_by(name: step_name)
        entry = record&.reasons("review")&.detect { |reason| reason["code"] == "variant_values_unconfirmed" }
        noted = record&.details.to_h.fetch("doubted", {})
        accepted = entry && State.mark(prepared, [ entry.merge("step" => step_name) ]).first["acknowledged"]
        @doubted = accepted ? Array(noted["unseen"]) : noted["variants"] || (entry ? true : [])
      end

      def step_name = self.class.step_name

      def description_lines = @description_lines ||= ListingDescription.for(product)

      # The versions of an option none of whose variants holds an edition
      # are compared in the approved photos: after the content review, and
      # while model work is off the step waits and gives no letter. A
      # listing whose review left no approved photo is read as before.
      def compare
        unless reviewed?
          context.require_model!
          raise Blocked, Pipeline::WAITING_FOR_REVIEW
        end
        proposal.compare!(compared_photos.any?, unseen: unseen_photos?)
      end

      # A photo the content review could not decide about, whatever its
      # reason, and nobody has: a version may be shown there and nowhere
      # else. Versions the other photos do not tell apart get no letter for
      # it (#101); once a person approved the photo or left it out, the input
      # moves and the step runs again.
      def unseen_photos? = prepared.images.any?(&:manual_review?)

      def compared_photos = @compared_photos ||= Ai::Photos.spread(prepared.images.map(&:verdict), Ai::Prompts::VariantOptions::MAX_PHOTOS)

      def values = @values ||= ShopValues.new
      def listed = @listed ||= product.variants.to_a
      def proposal
        @proposal ||= VariantProposal.new(
          values: values, listed: listed, prepared: prepared.variants.to_a, description: description_lines, doubted: doubted, title: product.original_title
        )
      end

      # Each option read by itself, as before two were put together (#116).
      def unpaired
        @unpaired ||= VariantProposal.new(values: values, listed: listed, prepared: prepared.variants.to_a, description: description_lines, doubted: doubted, pairs: false)
      end

      # The values read as before the supplier's letter was filler (#96, BB).
      def earlier = @earlier ||= VariantProposal.new(values: values, listed: listed, prepared: prepared.variants.to_a, labels: false, pairs: false)

      # The content review ran before this step in the same walk: its
      # record says how it ended.
      def reviewed? = prepared.steps.find_by(name: "image_review")&.succeeded?

      # Outside any transaction: one call, through Ai::Client, with the
      # product's budget.
      # The photos of a comparison are spread over the gallery; those of a
      # mixed option alone are the first five, as before.
      def ask
        compared = proposal.compared_options.map(&:number)
        photos =
          if compared.any? then compared_photos.map { |verdict| Ai::Photos.part(verdict, workspace: context.workspace) }
          elsif proposal.photos_wanted? then Ai::Photos.parts(prepared.images.map(&:verdict), workspace: context.workspace)
          else []
          end
        Ai::Tasks::ReadVariantOptions.new(client: context.client).call(
          product, title: product.original_title, options: proposal.asked_options, values: values, photos: photos, photo_values: proposal.edition_values,
          compare: compared, description: (description_lines if described?)
        )
      end

      def write(supplier_variant, assignment)
        variant = prepared.variants.detect { |row| row.variant_key == supplier_variant.variant_key } or return
        # A variant the shop has keeps its values: only a person changes them.
        return if variant.shop_variant.present?

        # Kept: two options that are put together name every variant or
        # none (#116), and what a variant holds stays meanwhile.
        unless assignment.kept
          variant.prepare(assignment.edition_origin || "derived", edition: assignment.edition)
          variant.prepare(assignment.color_origin || "derived", color: assignment.color)
          variant.prepare("derived", name: [ variant.edition, variant.color, variant.scale ].compact.join(" / ").presence || supplier_variant.name)
        end
        variant.unresolved_options = assignment.unresolved
        variant.save! if variant.changed?
      end

      def report(result, answer)
        review = []
        notes = []
        if result.gaps.any?
          review << reason("variant_values_missing", result.gaps.join(" "))
        elsif result.doubts.any?
          review << reason("variant_values_unconfirmed", [ *result.doubts, "Proposed: #{result.lines.join('; ')}." ].join(" "))
        end
        notes << reason("variant_values_proposed", "#{result.lines.join('; ')}.") if result.proposed?

        details = { "asked" => answer.present?, "options" => proposal.options.size }
        details["doubted"] = { "variants" => result.doubted, "unseen" => result.unseen } if result.doubts.any? || result.doubted.any?
        details["read_at"] = values.read_at&.utc&.iso8601 if proposal.to_read?
        details["photos"] = answer.photos if answer&.photos&.positive?
        details["description"] = answer.description if answer&.description&.positive?
        details["compared"] = proposal.compared_options.map(&:name) if proposal.compared_options.any?
        details["paired"] = proposal.pair_names if proposal.paired?
        details["versions"] = answer.versions.transform_keys(&:to_s) if answer&.versions&.any?
        details["cached"] = answer.cached if answer
        outcome(details: details, review: review, notes: notes)
      end
    end
  end
end
