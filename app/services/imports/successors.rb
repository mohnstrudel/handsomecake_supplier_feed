module Imports
  # A pre-order that returns in stock under a new URL joins its product
  # (owner, 2026-12-13; docs/IMPORT.md, "A successor listing").
  #
  # * Rule: which new listing may be the successor of which product of the
  #   shop. From the database alone: no model finds a candidate.
  # * Evidence: what the photos say, identical files first, then similar
  #   photos by their visual fingerprint. Code, no model.
  # * Verdict: whether the code joins by itself. The model's comparison
  #   (Ai::Tasks::CompareListings) is the fallback where the photos do not
  #   carry, and its likelihood is never enough on its own.
  #
  # The step that applies them is Steps::CompareSuccessor; a join, a refusal
  # and an undo are decisions (Imports::Decisions).
  module Successors
    # Who a join made by itself is recorded as: a fixed text, not an address.
    AUTOMATIC = "the import itself".freeze

    # What a join rests on (successor_candidates.carried_by), as a person reads it.
    CARRIED_BY = {
      "identical_photos" => "identical photos", "similar_photos" => "similar photos", "model" => "the model's comparison",
      "person" => "a person's decision"
    }.freeze

    # Why a pair was not joined by itself (successor_candidates.reasons;
    # Verdict, and the switch), as a person reads it.
    NOT_JOINED = {
      "several_candidates" => "the new listing may succeed more than one product of the shop",
      "several_successors" => "more than one new listing may succeed the product",
      "incomplete" => "the variants do not pair completely, or a pair states no scale or edition",
      "photos_do_not_carry" => "the photos do not carry a join (2 identical files, or 3 identical and similar photos, are needed)",
      "no_photos" => "a side has no approved photo",
      "not_compared" => "the model did not compare them",
      "comparison_refused" => "the model refused to compare them",
      "photos_unavailable" => "a photo of a listing could not be had",
      "comparison_doubts" => "the model's comparison does not carry a join (\"yes\", a likelihood of at least 90 and no difference are needed)",
      "switch_off" => "the import does not join by itself (IMPORT_JOIN_SUCCESSORS is off)"
    }.freeze

    module_function

    def carried_by_text(code) = CARRIED_BY.fetch(code.to_s, code.to_s.tr("_", " "))
    def not_joined_text(code) = NOT_JOINED.fetch(code.to_s, code.to_s.tr("_", " "))
  end
end
