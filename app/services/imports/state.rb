module Imports
  # Where a prepared product stands, from the state of its steps, from what
  # they reported and from what a person decided. Stored on the prepared
  # product so that lists and reports need no arithmetic.
  module State
    # Reasons a person can accept as they are: a doubt, not a gap. Every
    # other reason names something that is missing or undecided, and goes
    # away only when that is settled (a price, a character, a franchise, a
    # decision about an image).
    ACKNOWLEDGEABLE = %w[
      variant_option_unresolved analysis_refused product_type_unclear model_concerns franchise_conflict franchise_uncertain
      character_unconfirmed many_characters copy_length copy_money_amount translation_refused translation_incomplete possible_duplicate
    ].freeze

    module_function

    def refresh!(prepared)
      steps = prepared.steps.reload.to_a
      done = steps.select(&:succeeded?)
      exclusions = collect(done, "exclusion") + ruled_out(prepared)
      reviews = mark(prepared, collect(done, "review") + standing(prepared, steps))
      open = reviews.reject { |entry| entry["acknowledged"] }
      notes = collect(done, "notes")

      prepared.update!(
        state: state(prepared, steps, exclusions, open), eligibility: eligibility(steps, exclusions, open),
        review_reasons: reviews, exclusion_reasons: exclusions, notes: notes,
        prepared_at: steps.any? && steps.all? { |step| step.succeeded? || step.skipped? } ? (prepared.prepared_at || Time.current) : nil
      )
      prepared
    end

    def collect(steps, kind)
      steps.flat_map { |step| step.reasons(kind).map { |entry| entry.merge("step" => step.name) } }
    end

    def ruled_out(prepared)
      return [] unless prepared.ruled_out?

      [ { "code" => "manual_exclusion", "detail" => prepared.hold_note.presence || "Excluded by a person." } ]
    end

    # Reasons that follow from how things stand now, not from what a step
    # once found: they go away by themselves when the cause does.
    def standing(prepared, steps)
      reasons = []
      if prepared.primary_source.nil?
        reasons << { "code" => "supplier_listing_gone", "detail" => "The supplier's listing this product was made from no longer exists." }
      end
      reasons.concat(images(prepared)) if succeeded?(steps, "image_review")
      if succeeded?(steps, "franchise")
        franchise = prepared.franchise
        reasons << { "code" => "franchise_unknown", "detail" => "No franchise could be determined.", "step" => "franchise" } if franchise.nil?
        if franchise&.proposed?
          reasons << { "code" => "franchise_unconfirmed", "detail" => "\"#{franchise.name}\" is not a franchise of the shop yet.", "step" => "franchise" }
        end
      end
      reasons << { "code" => "manual_review", "detail" => prepared.review_note } if prepared.review_note.present?
      reasons
    end

    def succeeded?(steps, name) = steps.any? { |step| step.name == name && step.succeeded? }

    # The images as they count now, a person's decisions included.
    def images(prepared)
      images = prepared.images.reload.to_a
      return [] if images.empty?

      undecided = images.count(&:manual_review?)
      reasons = []
      if images.none?(&:approved?)
        reasons << { "code" => "no_approved_image", "detail" => "None of the #{images.size} images is approved.", "step" => "image_review" }
      end
      if undecided.positive?
        reasons << { "code" => "images_need_review", "detail" => "#{undecided} of #{images.size} images need a person's decision.", "step" => "image_review" }
      end
      reasons
    end

    # A reason a person accepted keeps its place in the list and is marked.
    # It counts again when its wording changes: then it is another finding.
    def mark(prepared, reasons)
      accepted = prepared.acknowledged_reasons.to_a
      reasons.map do |entry|
        match = ACKNOWLEDGEABLE.include?(entry["code"]) && accepted.find { |known| same?(known, entry) }
        match ? entry.merge("acknowledged" => true, "acknowledged_by" => match["by"], "acknowledged_at" => match["at"]) : entry
      end
    end

    def same?(known, entry) = %w[code step detail].all? { |key| known[key] == entry[key] }

    def state(prepared, steps, exclusions, open)
      return "excluded" if exclusions.any?
      return "review" if prepared.primary_source.nil?
      return "new" if steps.empty?
      return "failed" if steps.any?(&:failed?)
      return "waiting" unless steps.all? { |step| step.succeeded? || step.skipped? }

      open.any? ? "review" : "ready"
    end

    def eligibility(steps, exclusions, open)
      return "excluded" if exclusions.any?
      return "manual_review" if open.any?

      steps.any? && steps.all?(&:succeeded?) ? "eligible" : "undecided"
    end
  end
end
