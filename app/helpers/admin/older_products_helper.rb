module Admin
  # The words of the comparison of the shop's older products with the
  # supplier's catalogue (#51; docs/SHOPIFY.md, "The older products and the
  # supplier's catalogue"), on the page "Shop inventory" and its vendors'
  # page. Every class and every reason is a sentence that says what it means
  # and what a person can do; the tone of a badge only supports it. What is
  # said here is worked out by OlderProducts::Classes: the helper decides
  # nothing.
  module OlderProductsHelper
    CLASS_TONES = { "still_listed" => :good, "no_longer_listed" => :bad, "not_clear" => :warn, "left_out" => :neutral, "not_suppliers" => :neutral }.freeze

    # What each class means, for the panel and under its tab.
    CLASS_MEANS = {
      "still_listed" => "The supplier's catalogue shows the listing this product is: exactly one fits its studio and its whole name, or you said which one it is. Nothing is to do.",
      "no_longer_listed" => "The supplier's catalogue shows no listing that could be this product: none of its studio shares a word of the name, or you said so. " \
                            "This is the list a later step uses to set stock to 0, so look through it: a product that is here by mistake would stop selling.",
      "not_clear" => "The code cannot tell. For each product, choose the listing it is, say that the supplier no longer lists it, or leave it out. Until you choose, nothing follows for it.",
      "left_out" => "Products you left out. Nothing follows for them, whatever the catalogue shows, until you take that back.",
      "not_suppliers" => "Products of a vendor you marked as not this supplier's on the vendors' page. They are compared with nothing, and nothing follows for them."
    }.freeze

    # What every person's decision rests on, and when it stops counting.
    DECISIONS_STAND = "A decision stays until you take it back; no reading of the shop or of the catalogue overwrites it. " \
                      "It stops counting, and the product returns to “Not clear” with the reason, when the product's title or vendor is changed in the shop, " \
                      "when the listing you chose is no longer on the catalogue, or when the catalogue shows a listing that was not there when you decided. " \
                      "A product you left out, and a vendor that is not this supplier's, stay as they are whatever changes.".freeze

    def older_class_badge(klass) = badge(InventoryList::CLASS_WORDS.fetch(klass), CLASS_TONES.fetch(klass))

    # Who said it and when: "anna@example.com, 2026-12-24 10:00 UTC".
    def said_by(row) = safe_join([ row.decided_by, ", ", timestamp(row.created_at) ])

    # What a decision said, in words.
    def decision_words(decision)
      case decision.kind
      when "card" then "it is the listing “#{decision.card_title.presence || decision.card_external_id}”"
      when "none" then "the supplier no longer lists it"
      when "left_out" then "it is left out"
      end
    end

    # Why a product has its class and what to do, as one paragraph.
    def older_reason(verdict)
      decision = verdict.decision
      product = verdict.product
      decided = decision && safe_join([ "A decision of ", said_by(decision), ": #{decision_words(decision)}. " ])
      case [ verdict.klass, verdict.reason ]
      in [ "not_suppliers", _ ]
        safe_join([ "The vendor “#{product.vendor.presence || 'no vendor'}” is marked as not this supplier's (", said_by(verdict.vendor_decision),
                    "). Nothing follows for this product. To change that, untick the vendor on the vendors' page." ])
      in [ "left_out", _ ]
        safe_join([ "Left out (", said_by(decision), "). Nothing follows for this product, whatever the catalogue shows, until that is taken back." ])
      in [ "still_listed", "decided" ] then safe_join([ decided, "Nothing is to do." ])
      in [ "still_listed", _ ]
        "The supplier's catalogue shows exactly one listing of this studio with exactly this name, and no other listing of the studio that is near it. Nothing is to do."
      in [ "no_longer_listed", "decided" ] then safe_join([ decided, "If that was a mistake, take it back." ])
      in [ "no_longer_listed", _ ]
        "The supplier's catalogue shows listings of this studio, but in two complete readings none of them shares a word of this product's name. " \
          "If you know the supplier still lists it, leave it out."
      in [ "not_clear", "no_basis" ]
        safe_join([ "Not compared: the supplier's catalogue has not been read completely twice within the last #{CatalogWalk::CURRENT_FOR.in_days.to_i} days.",
                    (safe_join([ " ", decided, "It is kept, and counts again once the catalogue has been read." ]) if decision) ])
      in [ "not_clear", reason ] if decision then safe_join([ decided, lapse_words(reason, decision) ])
      in [ "not_clear", reason ] then unclear_words(reason, verdict)
      end
    end

    # A short mark of a candidate card: what kind of listing it is and whether it can be bought, as the card says.
    def card_state(card)
      [ { "pre_order" => "pre-order", "in_stock" => "in stock" }[card.kind], { "out_of_stock" => "sold out", "add_to_cart" => "can be bought" }[card.button] ].compact.join(", ")
    end

    private

    def lapse_words(reason, decision)
      case reason
      when "title_changed"
        "It was made for the title “#{decision.product_title}”. The title or the vendor has been changed in the shop since, so the decision no longer counts. Choose again."
      when "card_gone" then "The supplier's catalogue no longer shows that listing, so the decision no longer counts. Choose again: another listing, or that the supplier no longer lists it."
      when "card_taken" then "That listing now belongs to another product of the shop as well, so the decision no longer counts. Choose again, or leave one of the two products out."
      when "new_card" then "Since then the catalogue shows a listing that was not there when it was made (marked “new”), so the decision no longer counts. Choose again."
      end
    end

    def unclear_words(reason, verdict)
      product = verdict.product
      case reason
      when "title_form"
        "The title does not end with its studio (“… | by Studio”), so the code cannot tell whose listings to compare it with. " \
          "Decide for it yourself, or correct the title in Shopify and read the shop's inventory again."
      when "studio_differs"
        named = Shopify::Likeness.title_studio(product.title)
        differ = product.vendor.present? ? "The vendor (“#{product.vendor}”) and the studio the title names (“#{named}”) are not the same" : "The product has no vendor to check the studio the title names (“#{named}”) against"
        "#{differ}, so the code does not decide whose listings it belongs to. Decide for it yourself, or correct the vendor or the title in Shopify and read the shop's inventory again."
      when "several_cards" then "More than one listing of the catalogue fits this title exactly. Choose the one this product is."
      when "near_cards"
        "The catalogue has a listing of this studio that shares part of this product's name, but not the whole title: it may be this figure, or another version, edition or scale of it. Choose."
      when "card_for_several"
        "The listing that fits this title also fits another product of the shop (#{verdict.others.map { |other| "“#{other.title}”" }.to_sentence}). Choose for each product which listing it is, or leave one out."
      when "card_taken"
        "The listing that fits this title already belongs to another product of the shop: the import linked it, or it was chosen for that product. If this is a second product of the same figure, leave it out."
      when "studio_unknown"
        "The catalogue has never shown a listing under the studio name “#{product.vendor}”. Either the supplier removed everything of this studio, or it writes the name differently. " \
          "If you know that the supplier no longer lists this figure, say so. If you are not sure, leave it undecided."
      when "new_in_shop"
        first = product.first_read_at ? safe_join([ "was first read from the shop ", timestamp(product.first_read_at), ", after" ]) : "was not in a reading of the shop before"
        safe_join([ "This product ", first, " the catalogue's two readings began. Its listing may be newer than those readings and on no card yet, so the code does not call it “no longer listed”. " \
                                            "Decide yourself, or wait for the next two complete readings of the catalogue." ])
      end
    end
  end
end
