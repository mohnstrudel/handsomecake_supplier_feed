module Imports
  # Where a prepared product stands, from the state of its steps, from what
  # they reported and from what a person decided. Stored on the prepared
  # product so that lists and reports need no arithmetic.
  module State
    # Reasons a person can accept as they are: a doubt, not a gap. Every
    # other reason names something that is missing or undecided, and goes
    # away only when that is settled (a price, a character, a franchise, a
    # decision about an image). Few images left is a doubt: the product is
    # complete with the approved images it has. A variant value the model
    # was not sure of is a doubt; a value that is missing is not
    # (variant_values_missing). variant_option_unresolved is no longer
    # reported (#73) and stays for records written before.
    ACKNOWLEDGEABLE = %w[
      variant_option_unresolved variant_values_unconfirmed few_images_left analysis_refused product_type_unclear model_concerns franchise_conflict franchise_uncertain
      character_unconfirmed many_characters copy_length copy_money_amount translation_refused translation_incomplete possible_duplicate
    ].freeze

    VARIANTS_STEP = "variant_values".freeze
    VARIANTS_GAP = "variant_values_missing".freeze

    module_function

    # An optional step (Steps::Base.optional) reports like any other, but
    # whether it succeeded, waits or failed counts for neither the state,
    # the eligibility nor the time the product was prepared.
    def refresh!(prepared)
      steps = prepared.steps.reload.to_a
      required = steps.reject { |step| Pipeline.optional?(step.name) }
      done = steps.select(&:succeeded?)
      exclusions = collect(done, "exclusion") + ruled_out(prepared)
      # A step's stop (Steps::CompareSuccessor) is a review reason no person
      # can accept: only their decision ends it, and until then the product
      # is neither ready nor prepared.
      stops = collect(done, "stop")
      reviews = mark(prepared, unsettled(prepared, done, collect(done, "review")) + stops + standing(prepared, steps))
      open = reviews.reject { |entry| entry["acknowledged"] }
      notes = collect(done, "notes")
      finished = required.any? && required.all? { |step| step.succeeded? || step.skipped? } && stops.empty?

      prepared.update!(
        state: state(prepared, required, exclusions, open, stops), eligibility: eligibility(required, exclusions, open),
        review_reasons: reviews, exclusion_reasons: exclusions, notes: notes,
        prepared_at: finished ? (prepared.prepared_at || Time.current) : nil
      )
      prepared
    end

    def collect(steps, kind)
      steps.flat_map { |step| step.reasons(kind).map { |entry| entry.merge("step" => step.name) } }
    end

    # A person's editions end the wait of the variants with their decision
    # (#116): the gap the step variant_values reported is left out where the
    # step has not read the variants as they are now, every variant that is
    # offered is the shop's or has its edition from a person, nothing is
    # missing among them (check 12; Imports::VariantCompleteness) and the
    # record notes no open doubt. No step runs for it and nobody is asked:
    # the run the decision queues writes the step's own record, which
    # stands from then on, whatever it says.
    def unsettled(prepared, done, reviews)
      record = done.detect { |step| step.name == VARIANTS_STEP }
      return reviews unless record&.reasons("review")&.any? { |entry| entry["code"] == VARIANTS_GAP }
      return reviews unless variants_settled?(prepared, record)

      reviews.reject { |entry| entry["step"] == VARIANTS_STEP && entry["code"] == VARIANTS_GAP }
    end

    def variants_settled?(prepared, record)
      product = prepared.supplier_product
      return false if product.nil? || record.details.fetch("doubted", {}).values.any?(&:present?)
      return false unless VariantCompleteness.settled?(prepared.variants.reload)

      context = Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
      !Steps::ProposeVariantValues.new(context).recorded?(record)
    end

    def ruled_out(prepared)
      if prepared.joined?
        [ { "code" => "joined", "detail" => prepared.hold_note.presence || "The listing went into another product of the shop." } ]
      elsif prepared.ruled_out?
        [ { "code" => "manual_exclusion", "detail" => prepared.hold_note.presence || "Excluded by a person." } ]
      else
        []
      end
    end

    # Reasons that follow from how things stand now, not from what a step
    # once found: they go away by themselves when the cause does.
    def standing(prepared, steps)
      reasons = []
      # A joined product gave its listing to the product it went into.
      if prepared.primary_source.nil? && !prepared.joined?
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
      reasons.concat(untranslated_lines(prepared, steps))
      reasons << { "code" => "manual_review", "detail" => prepared.review_note } if prepared.review_note.present?
      reasons
    end

    # The lines of the versions a language has no words for (#117): one
    # reason per language, which goes once a person wrote them, without a
    # run. It quotes the English lines, so that an acceptance holds for
    # these words and for no others (#mark), and names them as the step left
    # them, so that it stays the same while a person writes one after
    # another.
    def untranslated_lines(prepared, steps)
      record = steps.detect { |step| step.name == Steps::TranslateDescription.step_name }
      Steps::TranslateDescription.untranslated(prepared, record).map do |language, lines|
        said = lines.map { |label, text| "#{label} (\"#{text}\")" }.to_sentence
        {
          "code" => "translation_incomplete", "step" => record.name,
          "detail" => "What #{said} #{lines.one? ? 'stands' : 'stand'} for has no usable #{PreparedVersionLine::LANGUAGES.fetch(language)} translation: " \
                      "the English words stand there. Write them under \"What the letters stand for\", or accept the finding."
        }
      end
    end

    def succeeded?(steps, name) = steps.any? { |step| step.name == name && step.succeeded? }

    # The images as they count now, a person's decisions included.
    def images(prepared)
      images = prepared.images.reload.to_a
      return [] if images.empty?

      approved = images.count(&:approved?)
      undecided = images.count(&:manual_review?)
      reasons = []
      if approved.zero?
        reasons << { "code" => "no_approved_image", "detail" => "None of the #{images.size} images is approved.", "step" => "image_review" }
      elsif (few = few_images_left(images, approved))
        reasons << few
      end
      if undecided.positive?
        reasons << { "code" => "images_need_review", "detail" => "#{undecided} of #{images.size} images need a person's decision.", "step" => "image_review" }
      end
      reasons
    end

    # The content review took most of the gallery (owner, 2026-12-11; #26,
    # question 6): it excluded at least one image, and fewer than half of
    # all images, or only one, are approved. An undecided image is not
    # approved, nor is one a person left out; what a person left out raises
    # nothing where the review excluded nothing. The detail names the
    # numbers, so an acceptance holds while they stay the same (#mark).
    def few_images_left(images, approved)
      excluded = images.count { |image| image.reviewed_status == "excluded" }
      return nil if excluded.zero? || (approved > 1 && approved * 2 >= images.size)

      {
        "code" => "few_images_left",
        "detail" => "The content review excluded #{excluded} of #{images.size} images; #{approved} #{approved == 1 ? 'is' : 'are'} approved. " \
                    "Look at the images, then accept the finding or exclude the product.",
        "step" => "image_review"
      }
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

    def state(prepared, steps, exclusions, open, stops)
      return "excluded" if exclusions.any?
      return "review" if prepared.primary_source.nil?
      return "new" if steps.empty?
      return "failed" if steps.any?(&:failed?)
      return "waiting" unless steps.all? { |step| step.succeeded? || step.skipped? }
      # Never ready while a step stopped the preparation, whatever was accepted.
      return "review" if stops.any?

      open.any? ? "review" : "ready"
    end

    def eligibility(steps, exclusions, open)
      return "excluded" if exclusions.any?
      return "manual_review" if open.any?

      steps.any? && steps.all?(&:succeeded?) ? "eligible" : "undecided"
    end
  end
end
