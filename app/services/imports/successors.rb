module Imports
  # A pre-order that closed, or a listing that is gone or shown as
  # discontinued, that returns in stock under a new URL joins its product
  # (owner, 2026-12-13, on #20 and #68; docs/IMPORT.md, "A successor
  # listing").
  #
  # * Rule: which new listing may be the successor of which product of the
  #   shop. From the database alone: no model finds a candidate.
  # * Titles: what the two titles say beyond the listing's state, the
  #   studio and the character. Code, no model; the first evidence.
  # * Evidence: what the photos say, identical files first, then similar
  #   photos by their visual fingerprint. Code, no model.
  # * TakenIn: what stands in for studio, character, variants and photos of
  #   a product that was taken in for its stock alone (#170): nobody prepared
  #   them.
  # * Verdict: whether the code joins by itself. The model's comparison
  #   (Ai::Tasks::CompareListings) is the fallback where the title and the
  #   photos do not carry, and its likelihood is never enough on its own.
  #
  # The step that applies them is Steps::CompareSuccessor; a join, a refusal
  # and an undo are decisions (Imports::Decisions). A proposal that no
  # longer stands lapses (Lapse; #71), and only the step opens it again.
  module Successors
    # Who a join made by itself is recorded as: a fixed text, not an address.
    AUTOMATIC = "the import itself".freeze

    # How the old listing of a pair is known (Rule::Closing).
    KNOWN_AS = %w[pre_order gone discontinued].freeze

    # What a join rests on (successor_candidates.carried_by), as a person reads it.
    CARRIED_BY = {
      "same_title" => "the same title", "identical_photos" => "identical photos", "similar_photos" => "similar photos", "model" => "the model's comparison",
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
      "title_differs" => "one title says a word the other lacks: a person decides, whatever the photos or the model say",
      "title_and_photo_needed" => "the former listing was no pre-order: a join by itself needs the same title and at least one identical or similar photo",
      "shop_pictures_unread" => "no picture of the shop's product was read (on Shop inventory, press \"Read the shop's pictures\")",
      "not_asked" => "a model is not asked about a product taken in for its stock",
      "chose_another" => "on Shop inventory a person chose another listing for the product while this one was shown",
      "said_not_listed" => "on Shop inventory a person said that this listing is not the product",
      "left_out" => "on Shop inventory a person left the product out",
      "chosen_elsewhere" => "on Shop inventory a person chose the new listing for another product of the shop",
      "switch_off" => "the import does not join by itself (IMPORT_JOIN_SUCCESSORS is off)"
    }.freeze

    # Why a proposal lapsed (successor_candidates.lapse_reason; Lapse), as a
    # person reads it.
    LAPSED = {
      "listing_paused" => "a person paused the new listing",
      "listing_excluded" => "a person excluded the new listing",
      "product_paused" => "a person paused the product of the shop",
      "product_excluded" => "a person excluded the product of the shop",
      "listing_in_shop" => "the new listing was linked to a product of the shop",
      "product_unlinked" => "the product of the shop lost its link to the shop",
      "product_listing_changed" => "the product of the shop reads another listing than the one proposed (a join was undone)",
      "another_joined" => "another proposal of one of the two was joined",
      "listing_gone" => "the new listing is gone",
      "listing_ruled_out" => "a step excluded the new listing",
      "no_longer_candidate" => "the rule no longer names the pair"
    }.freeze

    module_function

    # What a product of the shop is called: one taken in for its stock has no title but the shop's.
    def title_of(product) = product.title.presence || (product.shop_product&.title if product.stock_only?)

    def lapsed_text(code) = LAPSED.fetch(code.to_s, code.to_s.tr("_", " "))
    def carried_by_text(code) = CARRIED_BY.fetch(code.to_s, code.to_s.tr("_", " "))
    def not_joined_text(code) = NOT_JOINED.fetch(code.to_s, code.to_s.tr("_", " "))

    # How the old listing of a row is known (basis["former_listing"]
    # ["known_as"]). A row written before #68 has no such key, and every one
    # of them was a pre-order.
    def known_as(basis)
      value = basis.to_h.dig("former_listing", "known_as")
      KNOWN_AS.include?(value) ? value : "pre_order"
    end

    # What a row's stored title says (evidence["title"], Titles::Result#to_h):
    # "same", "differs" (a word on one side only), "unnamed" (a title does
    # not name the character), or nil where the row has none yet.
    def title_state(evidence)
      title = evidence.to_h["title"]
      return nil unless title.is_a?(Hash)
      return "same" if title["carries"] == true
      return "differs" if title.dig("left", "old") != title.dig("left", "new")

      "unnamed"
    end

    # Whether the row's stored evidence has at least one identical or
    # similar pair of photos (Evidence, which leaves out what other listings
    # have).
    def photo_agrees?(evidence)
      evidence = evidence.to_h
      Array(evidence["identical"]).any? || Array(evidence["similar"]).any?
    end
  end
end
