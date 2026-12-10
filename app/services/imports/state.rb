module Imports
  # Where a prepared product stands, from the state of its steps and from
  # what they reported. Stored on the prepared product so that lists and
  # reports need no arithmetic.
  module State
    module_function

    def refresh!(prepared)
      steps = prepared.steps.reload.to_a
      done = steps.select(&:succeeded?)
      exclusions = collect(done, "exclusion")
      reviews = collect(done, "review") + standing(prepared, steps)
      notes = collect(done, "notes")

      prepared.update!(
        state: state(prepared, steps, exclusions, reviews), eligibility: eligibility(steps, exclusions, reviews),
        review_reasons: reviews, exclusion_reasons: exclusions, notes: notes,
        prepared_at: steps.any? && steps.all? { |step| step.succeeded? || step.skipped? } ? (prepared.prepared_at || Time.current) : nil
      )
      prepared
    end

    def collect(steps, kind)
      steps.flat_map { |step| step.reasons(kind).map { |entry| entry.merge("step" => step.name) } }
    end

    # Reasons that follow from how things stand now, not from what a step
    # once found: they go away by themselves when the cause does.
    def standing(prepared, steps)
      reasons = []
      if prepared.primary_source.nil?
        reasons << { "code" => "supplier_listing_gone", "detail" => "The supplier's listing this product was made from no longer exists." }
      end
      if steps.any? { |step| step.name == "franchise" && step.succeeded? }
        franchise = prepared.franchise
        reasons << { "code" => "franchise_unknown", "detail" => "No franchise could be determined.", "step" => "franchise" } if franchise.nil?
        if franchise&.proposed?
          reasons << { "code" => "franchise_unconfirmed", "detail" => "\"#{franchise.name}\" is not a franchise of the shop yet.", "step" => "franchise" }
        end
      end
      reasons
    end

    def state(prepared, steps, exclusions, reviews)
      return "excluded" if exclusions.any?
      return "review" if prepared.primary_source.nil?
      return "new" if steps.empty?
      return "failed" if steps.any?(&:failed?)
      return "waiting" unless steps.all? { |step| step.succeeded? || step.skipped? }

      reviews.any? ? "review" : "ready"
    end

    def eligibility(steps, exclusions, reviews)
      return "excluded" if exclusions.any?
      return "manual_review" if reviews.any?

      steps.any? && steps.all?(&:succeeded?) ? "eligible" : "undecided"
    end
  end
end
