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
    # and nothing is asked about a product the review has not passed. What
    # code settles by itself is written without it, so that a listing whose
    # review waits for model work has the editions the successor rule counts
    # candidates by; an option of versions none of whose variants holds an
    # edition yet is not settled by code, and gets no letter meanwhile. A
    # product the review excluded is not reached at all.
    class ProposeVariantValues < Base
      step "variant_values"
      requires "variants"

      FIELDS = %w[edition color name].freeze

      # The supplier's options by name and the variants by position, so
      # that nothing moves with the order a jsonb column keeps. Not part of
      # it: the time of the shop's reading, the prompt and the model, and
      # the letters and the editions of an option of versions given before
      # (they are kept, like a surcharge). The shop's lists and the photos
      # only where they are read: for a listing with an option of versions,
      # the photos a comparison would be shown and whether the review
      # succeeded, whether or not its variants hold editions already, so
      # that the input does not move with what the step wrote.
      def input = shape(VariantProposal::VERSION, scope: true)

      # The input in the shape of 2026-12-14, before the photos were
      # compared (#79): a record taken in it holds while what it read is the
      # same, so that the deploy made nothing due and asked no model again.
      # Where what it read changed, the step runs with the present rule.
      def alternate_fingerprints = [ Fingerprint.digest(shape(VariantProposal::VERSION_BEFORE_SCOPE, scope: false)) ]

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

      private

      def shape(rule, scope:)
        data = {
          "variants" => product.variants.map { |variant| [ variant.variant_key, VariantProposal.options_of(variant) ] },
          "prepared" => prepared.variants.map { |variant| [ variant.variant_key, variant.status, variant.scale, variant.shop_variant.present? ] },
          "locked" => prepared.variants.filter_map { |variant|
            locked = (variant.locked_fields & FIELDS).sort
            [ variant.variant_key, locked.index_with { |field| variant.public_send(field) } ] if locked.any?
          },
          "rule" => rule
        }
        return data unless proposal.to_read?

        versions = scope && proposal.version_options.any?
        photos = versions ? Ai::Photos.spread(prepared.images, Ai::Prompts::VariantOptions::MAX_PHOTOS) : Ai::Photos.chosen(prepared.images)
        data.merge(
          "title" => product.original_title,
          "shop" => (VariantProposal::KINDS_IN_INPUT.index_with { |kind| values.names(kind) } if values.read?),
          **(versions || proposal.mixed_by_words? ? { "photos" => photos.map(&:sha256) } : {}),
          # Where a model is to be asked the step waits for the content
          # review: the input moves once the review succeeded, so that the
          # wait is not taken up again before (Pipeline#stays_blocked?).
          **(versions || proposal.needs_model_by_words? ? { "reviewed" => reviewed? } : {})
        )
      end

      # The versions of an option none of whose variants holds an edition
      # are compared in the approved photos: after the content review, and
      # while model work is off the step waits and gives no letter. A
      # listing whose review left no approved photo is read as before.
      def compare
        unless reviewed?
          context.require_model!
          raise Blocked, Pipeline::WAITING_FOR_REVIEW
        end
        proposal.compare!(compared_photos.any?)
      end

      def compared_photos = @compared_photos ||= Ai::Photos.spread(prepared.images.map(&:verdict), Ai::Prompts::VariantOptions::MAX_PHOTOS)

      def values = @values ||= ShopValues.new
      def listed = @listed ||= product.variants.to_a
      def proposal = @proposal ||= VariantProposal.new(values: values, listed: listed, prepared: prepared.variants.to_a)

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
          compare: compared
        )
      end

      def write(supplier_variant, assignment)
        variant = prepared.variants.detect { |row| row.variant_key == supplier_variant.variant_key } or return
        # A variant the shop has keeps its values: only a person changes them.
        return if variant.shop_variant.present?

        variant.prepare(assignment.edition_origin || "derived", edition: assignment.edition)
        variant.prepare(assignment.color_origin || "derived", color: assignment.color)
        variant.prepare("derived", name: [ variant.edition, variant.color, variant.scale ].compact.join(" / ").presence || supplier_variant.name)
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
        details["read_at"] = values.read_at&.utc&.iso8601 if proposal.to_read?
        details["photos"] = answer.photos if answer&.photos&.positive?
        details["compared"] = proposal.compared_options.map(&:name) if proposal.compared_options.any?
        details["versions"] = answer.versions.transform_keys(&:to_s) if answer&.versions&.any?
        details["cached"] = answer.cached if answer
        outcome(details: details, review: review, notes: notes)
      end
    end
  end
end
