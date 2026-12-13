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
  end
end
