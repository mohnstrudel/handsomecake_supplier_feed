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

    # The keys of "Needs clarification" (decide_controller.js), as the line above the list names them.
    KEYS = { "n" => "next product", "p" => "previous one", "1–9" => "it is this listing", "0" => "no longer listed", "x" => "leave it out", "u" => "not decided", "v" => "pictures large", "s" => "save the page" }.freeze

    # What each class means, for the panel and under its tab.
    CLASS_MEANS = {
      "still_listed" => "The supplier still lists this figure: exactly one listing in the supplier's catalogue has the same studio and the same name, or a pre-order and an in-stock listing have, and then the in-stock listing counts; " \
                          "or one listing shows the same picture, or a model takes one for the same statue, and nothing in the two titles speaks against it; or you chose the listing yourself. " \
                          "To have the app keep its stock, take it in on the page “Take in for the stock”.",
      "no_longer_listed" => "The supplier no longer lists this figure: no listing of its studio in the supplier's catalogue has a word of the figure's name, and none in the whole catalogue is known to show a picture of it; or you said so yourself. " \
                            "The app cannot see when the supplier uses another name for the same figure. " \
                            "The stock file is made from this list: it sets what customers can buy to your own free units, else 0. So please look through it: a product that is here by mistake would stop selling.",
      "not_clear" => "The app cannot tell whether the supplier still lists these. For each product, choose the right listing, say that the supplier no longer lists it, or leave it out. " \
                     "Until you choose, nothing changes for it.",
      "left_out" => "Products you left out. No later step touches them, whatever the supplier's catalogue shows, until you take that back.",
      "not_suppliers" => "Products of a vendor you marked as not this supplier's on the vendors' page. They are not compared, and no later step touches them."
    }.freeze

    # What a person can say of a vendor, and what follows from it.
    VENDOR_WORDS = {
      "Not this supplier's" => "Its products come from somewhere else. They are not compared, and no later step touches them.",
      "The supplier lists nothing of this studio" =>
        "The supplier used to sell this studio and removed all of it. The products named beside the choice, and only those, become “No longer listed”: the stock file then sets what customers can buy of them to your own free units, else 0. " \
        "This ends by itself when the supplier's catalogue shows a new listing that may be of this studio: the product is then compared again.",
      "At the supplier this studio is …" =>
        "The supplier writes the studio's name differently than your shop. The app then compares the vendor's products with the listings of the studio you name. " \
        "Products that match become “Still listed”. The others stay under “Needs clarification”, also where that studio has no listing of the figure: then you say of each product that the supplier no longer lists it."
    }.freeze
    # How many studios written like the vendor are offered as choices of their own; every other can be picked from the list.
    OFFERED = 5

    # What every person's decision rests on, and when it stops counting.
    DECISIONS_STAND = "Your decision stays until you take it back; the app never changes it. " \
                      "But if something it was based on changes, it no longer counts, and the product is back under “Needs clarification” with the reason. That happens when the product's title or vendor is changed in Shopify, " \
                      "when the listing you chose disappears from the catalogue or gets another title, and when a similar listing appears that was not there when you decided. " \
                      "Products you left out, and vendors that are not this supplier's, always stay as you set them.".freeze

    # Below the listings of a product that are all known to be another product's (Classes#others_cards): what is known, and what it does not prove.
    OTHERS_CARDS = "Every listing here fits another product of your shop by its title and shows that product's picture, and the app found no picture of this product on any listing. " \
                   "The app does not say by itself that the supplier no longer lists the product: two titles can mean the same figure, and an in-stock listing often has new photos. Compare the names and the pictures, then choose.".freeze

    # Why a product got no answer in a run (ModelComparisonRun::FAILURES).
    MODEL_WITHOUT = {
      "cut_off" => "because the run ended there", "no_answer" => "because a server did not answer",
      "picture" => "because a server sent something else than a picture", "question" => "because the model's API did not answer the question"
    }.freeze

    # Why the model said nothing of a listing (ModelComparison::RESULTS).
    MODEL_NOTHING = {
      "refused" => "it declined.", "unusable" => "its answer could not be read.",
      "held_back" => "the content review did not approve the pictures.", "unavailable" => "a picture is gone or damaged."
    }.freeze

    # A picture the content review did not approve, in the place it would stand in (HeldBackPicture::STATUSES).
    HELD_BACK = { "excluded" => "Held back by the content review", "manual_review" => "Not approved by the content review" }.freeze

    # What follows where a person says that the supplier no longer lists a product the app found by its look.
    NONE_MEANS = "The product then goes to “No longer listed”: the stock file sets what customers can buy of it to your own free units, else 0. You can take that back there.".freeze

    # The large view of such a picture.
    def held_back_tile(status) = tag.span(HELD_BACK.fetch(status), class: "flex h-[52vh] items-center justify-center bg-subtle p-4 text-center text-sm text-muted max-sm:h-[36vh]", data: { held_back: status })

    # Of a product with such pictures in the shop. positions: their places there.
    def held_back_words(positions)
      "The content review of the app did not approve your #{positions.map(&:ordinalize).to_sentence} #{'picture'.pluralize(positions.size)}, so #{positions.one? ? 'it is' : 'they are'} not shown here, and no model compared #{positions.one? ? 'it' : 'them'}. " \
        "The review can be wrong, and nothing follows from it by itself. Please look at the pictures of this product in your shop."
    end

    # Why a model's yes does not count by itself: words that stand in one of the two titles only (Verdict#one_sided).
    def one_sided_words(words) = "But #{words.first(4).map { |word| "“#{word}”" }.to_sentence} #{words.one? ? 'stands' : 'stand'} in one of the two titles only, and a picture may not show what that means. So the app leaves it to you."

    # Of a listing found by its look: what the name in the shop has beyond it.
    def name_beyond_words(words) = "Your title also says #{words.first(4).map { |word| "“#{word}”" }.to_sentence}, and the listing does not. Look whether it is the same figure and version."

    # Why products got no answer in a run (ModelComparisonRun#failures): "2 since a picture could not be used".
    def without_answer(failures)
      failures.values.tally.sort_by { |why, count| [ -count, why ] }.map { |why, count| "#{number_with_delimiter(count)} #{MODEL_WITHOUT.fetch(why)}" }.to_sentence
    end

    # The key that ticks the choice it stands behind; not on a phone, and not read out: the label is the choice's name.
    def key_hint(key) = tag.span(safe_join([ "key ", tag.kbd(key, class: "font-mono text-ink") ]), class: "ml-2 text-xs text-muted max-sm:hidden", aria: { hidden: true })

    # The word that stands for a vendor, or that it was taken back.
    def vendor_word(decision)
      case decision.word
      when "not_suppliers" then "Not this supplier's."
      when "nothing_listed" then "The supplier lists nothing of this studio."
      when "known_as" then "At the supplier this studio is “#{decision.known_as}”."
      when "taken_back" then "Taken back."
      end
    end

    # What the supplier's catalogue shows under a vendor's name.
    def vendor_on_catalogue(vendor)
      if vendor.cards.nil? then "the catalogue was not read twice"
      elsif vendor.cards.positive? then "#{pluralize(number_with_delimiter(vendor.cards), 'listing')} on the catalogue#{' of a part of this name' unless vendor.on_catalogue?}"
      elsif vendor.known? then "no listing on the catalogue now; it showed some before"
      else "nothing under this name on the catalogue"
      end
    end

    def units_on_offer(units) = "#{pluralize(number_with_delimiter(units), 'unit')} on offer"

    # "3 still listed, 1 needing clarification": the classes of a vendor's products, with their numbers.
    def vendor_classes(vendor)
      counts = vendor.rows.map { |row| row.verdict.klass }.tally
      InventoryList::CLASS_WORDS.filter_map { |klass, words| "#{number_with_delimiter(counts[klass])} #{klass == "not_clear" ? "needing clarification" : words.downcase_first}" if counts[klass] }.to_sentence
    end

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
    # taken_in: it was taken in for its stock, and its stock is the shop's still.
    def older_reason(verdict, taken_in: false)
      step = taken_in ? "It was taken in for its stock. Take the stock over on its page." : "It can be taken in for its stock."
      decision = verdict.decision
      product = verdict.product
      decided = decision && safe_join([ "A decision of ", said_by(decision), ": #{decision_words(decision)}. " ])
      case [ verdict.klass, verdict.reason ]
      in [ "not_suppliers", _ ]
        safe_join([ "The vendor “#{product.vendor.presence || 'no vendor'}” is marked as not this supplier's (", said_by(verdict.vendor_decision),
                    "). It is not compared, and no later step touches it. To change that, take it back on ", vendors_page(product), "." ])
      in [ "left_out", _ ]
        safe_join([ "Left out (", said_by(decision), "). No later step touches this product, whatever the catalogue shows, until you take that back." ])
      in [ "still_listed", "decided" ] then safe_join([ decided, step ])
      in [ "still_listed", "in_stock_first" ]
        safe_join([ compared_words(verdict), "The supplier's catalogue shows two listings of this studio with exactly this name: an in-stock listing and a pre-order. The in-stock listing counts, even while it is sold out. #{step}" ])
      in [ "still_listed", "same_statue" ] then safe_join([ compared_words(verdict), "#{same_statue_words(verdict)} #{step}" ])
      in [ "still_listed", "followed" ]
        "This product was taken in for its stock with an earlier listing. The supplier listed the same statue again, and the product follows that listing now. Take the stock over on its page."
      in [ "still_listed", "same_picture" ] then safe_join([ compared_words(verdict), "#{same_picture_words(verdict)} #{step}" ])
      in [ "still_listed", _ ]
        safe_join([ compared_words(verdict), "The supplier's catalogue shows exactly one listing of this studio with exactly this name. #{step}" ])
      in [ "no_longer_listed", "decided" ] then safe_join([ decided, "If that was a mistake, take it back.", picture_beside(verdict) ])
      in [ "no_longer_listed", "nothing_listed" ]
        safe_join([ vendor_said(verdict), " No listing of the catalogue begins with this studio's name, so that counts for this product. If it was a mistake, take it back on ", vendors_page(product), ".", picture_beside(verdict) ])
      in [ "no_longer_listed", _ ]
        safe_join([ compared_words(verdict), "The supplier's catalogue shows listings of this studio, but in two complete readings none of them has a word of the figure's name. " \
                                             "If you know the supplier still lists it, leave it out.", unread_words(verdict), former_words(verdict) ])
      in [ "not_clear", "no_basis" ]
        safe_join([ "Not compared: the supplier's catalogue has not been read completely twice within the last #{CatalogWalk::CURRENT_FOR.in_days.to_i} days.",
                    (safe_join([ " ", decided, "It is kept, and counts again once the catalogue has been read." ]) if decision) ])
      in [ "not_clear", reason ] if decision then safe_join([ decided, lapse_words(reason, verdict) ])
      in [ "not_clear", "studio_differs" ] then unclear_words("studio_differs", verdict)
      in [ "not_clear", reason ] then safe_join([ ended_words(verdict), compared_words(verdict), unclear_words(reason, verdict), former_words(verdict) ])
      end
    end

    # A short mark of a candidate card: what kind of listing it is and whether it can be bought, as the card says.
    def card_state(card)
      [ { "pre_order" => "pre-order", "in_stock" => "in stock" }[card.kind], { "out_of_stock" => "sold out", "add_to_cart" => "can be bought" }[card.button] ].compact.join(", ")
    end

    # What the pictures say of a listing beside a product (OlderProducts::Pictures::Mark): a badge where the same picture was found.
    def picture_mark(mark) = mark.found? ? badge(picture_words(mark), :good) : picture_words(mark)

    def picture_words(mark)
      case mark.kind
      when :same then "Same picture as your #{mark.picture.position.ordinalize}"
      when :earlier then "Showed your #{mark.picture.position.ordinalize} picture before"
      when :other then "Another picture"
      when :not_read then "Pictures not read yet"
      when :unreadable then "Pictures cannot be compared"
      when :none then "The listing has no picture"
      when :no_own then "Your product has no picture in the shop"
      end
    end

    # "3 pictures could not be read: 2 no longer there and 1 damaged." failed: { class => number }.
    def pictures_not_read(failed)
      words = failed.each_with_object(Hash.new(0)) { |(name, count), sums| sums[InventoryPictures::FAILURES.fetch(name, "broken off")] += count }
      "#{pluralize(number_with_delimiter(failed.values.sum), 'picture')} could not be read: #{words.sort_by { |why, count| [ -count, why ] }.map { |why, count| "#{number_with_delimiter(count)} #{why}" }.to_sentence}."
    end

    # What a model said of a listing beside a product (ModelComparison).
    def model_words(answer)
      return "The model could not compare this listing: #{MODEL_NOTHING.fetch(answer.result)}" unless answer.answered?

      sure = "(#{answer.likelihood} of 100 for the same statue)"
      case answer.same_statue
      when "yes" then "The model takes it for the same statue #{sure}#{answer.differences.any? ? ', but names a difference:' : '.'}"
      when "no" then "The model takes it for another statue #{sure}#{answer.differences.any? ? ':' : '.'}"
      else "The model could not tell whether it is the same statue #{sure}#{answer.differences.any? ? ':' : '.'}"
      end
    end

    # "Pose: the left arm is raised."
    def model_difference(difference) = "#{difference['aspect'].presence&.upcase_first || 'Other'}: #{difference['detail']}"

    # Beside a listing that fits another product of the shop and shows its picture (Classes#others_cards).
    def other_words(other)
      safe_join([ "It fits your product ", link_to("“#{other.title}”", admin_shop_inventory_path(q: other.title, anchor: "list"), class: "underline"), " by its title, and shows its picture." ])
    end

    # Under a listing that belongs to another product, in the place of its choice: whose it is, and what to do first.
    def owner_words(owner)
      return "The import has linked this listing to #{product_words(owner)}, so it cannot be chosen here." if owner.by == "import"

      there = owner.title ? link_to("open that product", admin_shop_inventory_path(q: owner.title, anchor: "list"), class: "underline") : "open that product"
      safe_join([ "This listing was chosen for #{product_words(owner)}. If it is the listing of the product here, ", there, " and take its decision back first." ])
    end

    private

    def product_words(owner) = owner.title ? "“#{owner.title}”" : "another product of the shop"

    # What a person said of a product's vendor, who and when.
    def vendor_said(verdict) = safe_join([ "Said on the vendors' page (", said_by(verdict.vendor_decision), "): #{vendor_word(verdict.vendor_decision).downcase_first}" ])
    def vendors_page(product) = link_to("the vendors' page", admin_shop_inventory_vendors_path(q: product.vendor), class: "underline")

    # Of a product a person's "the supplier lists nothing of this studio" does not count for: that it was said, and why it does not count.
    def ended_words(verdict)
      return "" unless verdict.vendor_decision&.nothing_listed?

      ended = verdict.nothing_listed_ended if verdict.reason == "studio_unknown"
      why =
        case ended
        when nil then "It does not count for this product, for the following reason."
        when :not_shown then "It does not count for this product, because the product was not among those the page showed then."
        else "It no longer counts for this product, because the catalogue shows “#{ended.title}” since then, which may be of this studio."
        end
      safe_join([ vendor_said(verdict), " #{why} " ])
    end

    # Of a product that has listings beside it only because its vendor was once said to be another studio.
    def former_words(verdict)
      " The page also shows similar listings of a studio this vendor was once said to be on the vendors' page." if verdict.former.any?
    end

    # Of a product whose vendor a person said to be another studio, or whose vendor is not the studio its title names: which it was compared as, and why.
    # Nothing for any other.
    def compared_words(verdict)
      return safe_join([ vendor_said(verdict), " So the app compared the product with the listings of that studio. " ]) if verdict.known_as

      studio = verdict.compared_as
      return "" unless studio

      "#{differ_words(verdict.product)}. The catalogue has shown listings of “#{studio}” only, so the app compared the product with those. "
    end

    def differ_words(product) = "The vendor (“#{product.vendor}”) and the studio the title names (“#{Shopify::Likeness.title_studio(product.title)}”) are not the same"

    # Of a product the code found by its picture: which listing shows it, and that the titles do not say the same.
    def same_picture_words(verdict)
      pictured = verdict.pictured.map(&:external_id)
      shown =
        if verdict.pre_order.nil? then "A listing of the supplier's catalogue shows the same picture as this product"
        elsif pictured.include?(verdict.card.external_id) then "An in-stock listing of the supplier's catalogue shows the same picture as this product, and there is a pre-order with the same title. The in-stock listing counts, even while it is sold out"
        else "A pre-order of the supplier's catalogue shows the same picture as this product, and there is an in-stock listing with the same title. The in-stock listing counts, even while it is sold out"
        end
      "#{shown}. By the titles alone the app could not tell, but nothing in them speaks against it. If it is another version or size, #{not_it_words(verdict)}.#{on_sale_words(verdict.on_sale_beside)}"
    end

    def not_it_words(verdict) = verdict.none_offered? ? "leave the product out or say that the supplier no longer lists it" : "leave the product out"

    # Of a product the code found by a model's answer.
    def same_statue_words(verdict)
      pair = " There is a pre-order and an in-stock listing of it, and the in-stock listing counts, even while it is sold out." if verdict.pre_order
      "A model compared the pictures and takes #{pair ? 'both listings' : 'this listing'} for the same statue.#{pair} By the titles alone the app could not tell, but nothing in them speaks against it. " \
        "The model can be wrong: if it is another figure, version or size, #{not_it_words(verdict)}.#{on_sale_words(verdict.on_sale_beside, not_it: 'the model sees another statue in')}"
    end

    # The listing found by the picture can no longer be bought, and others of the figure can.
    # not_it: why the app does not take the product for them, up to "it" or "them".
    def on_sale_words(cards, not_it: "the app did not find your picture on")
      return "" if cards.empty?

      names = cards.map { |card| "“#{card_name(card)}”" }.to_sentence
      " The listing that counts is not on sale any more, or the catalogue does not say that it is. #{names} #{cards.one? ? 'names' : 'name'} the same figure too and may still be on sale, but #{not_it} #{cards.one? ? 'it' : 'them'}. " \
        "If your product is #{cards.one? ? 'that one' : 'one of those'}, leave the product out."
    end

    # Of a product the titles call "no longer listed", though not every picture of it was read: that no listing shows it is not known then.
    def unread_words(verdict)
      " Not every picture of it in your shop could be read yet, so a listing may show one of them. Look at the supplier's page yourself, or read the shop's pictures first." if verdict.picture_unread?
    end

    # Of a product a person said the supplier no longer lists, while a listing shows its picture that the person was not shown: the word stands, and the person may want to know.
    def picture_beside(verdict)
      shown = Array(verdict.decision&.candidates).map { |card| card["id"] }
      card = verdict.pictured.find { |one| shown.exclude?(one.external_id) } unless verdict.common_picture?
      return "" unless card

      " But the listing “#{card_name(card)}” shows the same picture as this product, or showed it before. The app does not change what you said. If the listing is this figure, take it back."
    end

    def card_name(card) = card.title.presence || "Listing #{card.external_id}"

    # Why the listing with the product's picture does not count by itself (Fit::Against, or a listing of another size).
    def against_words(verdict)
      speaks = verdict.speaks
      return "The listing “#{card_name(verdict.size)}” says the same with another size." unless speaks

      quoted = ->(phrases, title) { phrases.map { |phrase| "“#{OlderProducts::Fit.as_written(phrase, title)}”" }.to_sentence }
      [
        ("the listing says #{quoted.(speaks.card, speaks.title)}, and your title does not" if speaks.card.any?),
        ("your title says #{quoted.(speaks.shop, verdict.product.title)}, and the listing does not" if speaks.shop.any?),
        ("the sizes in the two titles do not agree" if speaks.scales),
        ("the listing names another material" if speaks.material),
        ("one of the two titles has a word in another script that the other does not have" if speaks.script),
        ({ "card" => "the listing names a second figure", "shop" => "your title names a second figure" }[speaks.figures] if speaks.figures)
      ].compact.join("; ").upcase_first + "."
    end

    def lapse_words(reason, verdict)
      case reason
      when "title_changed"
        "It was made for the title “#{verdict.decision.product_title}”. The title or the vendor has been changed in the shop since, so the decision no longer counts. Choose again."
      when "card_gone" then "The supplier's catalogue no longer shows that listing, so the decision no longer counts. Choose again: another listing, or that the supplier no longer lists it."
      when "card_taken"
        owner = verdict.owner(verdict.classes.catalogue.card(verdict.decision.card_external_id))
        if owner.by == "import" then "The import has linked that listing to #{product_words(owner)} since, so the decision no longer counts. Choose something else, or leave this product out."
        else "That listing was chosen for #{product_words(owner)} as well, and a listing belongs to one product only, so neither decision counts. Take back the one that is wrong."
        end
      when "card_renamed"
        "The supplier has given that listing another title since, so it may show another figure now and the decision no longer counts. Open the listing, then choose again."
      when "new_card"
        studio = verdict.unseen_studio
        word = verdict.vendor_decision
        if studio && word&.known_as == studio && word.created_at > verdict.decision.created_at
          return "Since then you said that at the supplier this studio is “#{studio}”. That studio has a similar listing you were not shown when you decided (marked “new”), so the decision no longer counts. Choose again."
        elsif studio && word&.known_as != studio
          return "On the vendors' page this studio was once said to be “#{studio}”. That studio has a similar listing you were not shown when you decided (marked “new”), so the decision no longer counts. Choose again."
        end

        "Since then the app found a similar listing you were not shown when you decided, or that had another title then (marked “new”), so the decision no longer counts. Choose again."
      end
    end

    def unclear_words(reason, verdict)
      product = verdict.product
      case reason
      when "title_form"
        "The title does not end with its studio (“… | by Studio”), so the app cannot tell whose listings to compare it with. " \
          "Please decide yourself, or correct the title in Shopify and read the shop's inventory again."
      when "studio_differs"
        if verdict.compared_as
          return safe_join([ compared_words(verdict), "None of them has a word of the figure's name. Because the vendor and the studio differ, the app does not say by itself that the supplier no longer lists it. " \
                                                      "Please decide yourself, or correct the vendor or the title in Shopify and read the shop's inventory again." ])
        end

        differ = product.vendor.present? ? differ_words(product) : "The product has no vendor to check the studio the title names (“#{Shopify::Likeness.title_studio(product.title)}”) against"
        "#{differ}, so the app cannot tell whose listings to compare it with. Please decide yourself, or correct the vendor or the title in Shopify and read the shop's inventory again."
      when "not_at_studio"
        safe_join([ "None of them has a word of the figure's name. Because that rests on the studio you named, the app does not say by itself that the supplier no longer lists the product. " \
                    "If you know that, say so. If the studio is wrong, change it on ", vendors_page(product), "." ])
      when "several_cards" then "More than one listing of the catalogue fits this title exactly. Choose the one this product is."
      when "near_cards"
        if verdict.fitting.many?
          return "An in-stock listing and a pre-order fit this title. The in-stock listing would count, but the catalogue does not say that it can still be bought: it is sold out, or its button is not known. " \
                 "Another listing of this studio names the same figure and may be on sale, with a title that does not say the same. The product may be that one. Open the listings, compare, and choose."
        elsif verdict.fitting.any?
          return "One listing fits this title, but the catalogue does not say that it can still be bought: it is sold out or closed, or its button is not known. " \
                 "Another listing of this studio names the same figure and may be on sale, with a title that does not say the same. The product may be either. Open both listings, compare, and choose."
        end

        "The catalogue has a listing of this studio that shares part of this product's title, but the two titles do not say the same: it may be this figure, or another version, edition or scale of it. " \
          "Open the listing, compare, and choose."
      when "card_for_several"
        fits = verdict.fitting.many? ? "An in-stock listing and a pre-order fit this title, and at least one of them also fits" : "The listing that fits this title also fits"
        "#{fits} another product of the shop (#{verdict.others.map { |other| "“#{other.title}”" }.to_sentence}). A listing belongs to one product only: choose it for the right one, and for the other say that the supplier no longer lists it, or leave it out."
      when "card_taken"
        # One of the cards that fit has an owner.
        owner = verdict.candidates.lazy.select { |card| verdict.fitting.include?(card.external_id) }.filter_map { |card| verdict.owner(card) }.first
        "#{verdict.fitting.many? ? 'One of the two listings that fit' : 'The listing that fits'} this title already belongs to #{product_words(owner)}: #{owner.by == 'import' ? 'the import linked it' : 'it was chosen for that product'}. If this is a second product of the same figure, leave it out."
      when "picture_name"
        "The listing “#{card_name(verdict.pictured.first)}” shows the same picture as this product, but the names differ: each title has a word of a name that the other does not have. " \
          "One picture can show several figures, and one figure can have several names, so the picture does not tell. Open the listing, compare, and choose."
      when "picture_version"
        "A listing shows the same picture as this product, but the titles may mean two versions or sizes. #{against_words(verdict)} The supplier often uses one picture for several versions, so the picture does not tell. Open the listing, compare, and choose."
      when "picture_several"
        "More than one listing shows a picture of this product (they are marked below), so the picture does not tell which one it is. They may be two versions of it. Open them, compare, and choose."
      when "picture_taken"
        others = verdict.others.map { |other| "“#{other.title}”" }
        owner = verdict.pictured.lazy.filter_map { |card| verdict.owner(card) }.first
        whose = owner.nil? && others.any? ? "may also be the listing of #{others.first(3).to_sentence}" : "already belongs to #{owner ? product_words(owner) : 'another product of the shop'}"
        "A listing shows the same picture as this product, but it #{whose}. A listing belongs to one product only: choose it for the right one, and for the other say that the supplier no longer lists it, or leave it out."
      when "picture_other_studio"
        "The listing “#{card_name(verdict.pictured.first)}” shows the same picture as this product, but it is of another studio than the app compared the product with. Two studios can also make the same figure. Open the listing, compare, and choose."
      when "picture_elsewhere"
        "#{verdict.fitting.many? ? 'More than one listing fits' : 'One listing fits'} this title, but the picture of this product is on another listing, and not on #{verdict.fitting.many? ? 'those' : 'that one'}. So one of the two is misleading. Open the listings, compare, and choose."
      when "picture_found"
        return "No listing of this studio has a word of the figure's name, but the catalogue shows the product's picture. Many listings show that picture, or several products of your shop have it, so it may say nothing. The app does not say by itself that the supplier no longer lists the product. Please decide yourself." if verdict.common_picture?

        "The listing “#{card_name(verdict.pictured.first)}” shows the same picture as this product, or showed it before, but its title does not name the figure. It may be this figure under another name. Open the listing, compare, and choose."
      when "card_missed"
        if verdict.fitting.empty?
          return "A listing shows the same picture as this product, but it may have been taken down: the latest complete reading of the catalogue did not find it, or its page is gone. " \
                 "Open the listing. If it is there, choose it; if it is gone, say that the supplier no longer lists it; or wait for the next complete reading of the catalogue."
        elsif verdict.fitting.many?
          return "An in-stock listing and a pre-order fit this title. The in-stock listing would count, but it may have been taken down: the latest complete reading of the catalogue did not find it, or its page is gone. " \
                 "Open it. If it is there, choose it; if it is gone, choose the pre-order; or wait for the next complete reading of the catalogue."
        end

        "One listing fits this title, but it may have been taken down: the latest complete reading of the catalogue did not find it, or its page is gone. " \
          "Open the listing. If it is there, choose it; if it is gone, say that the supplier no longer lists it; or wait for the next complete reading of the catalogue."
      when "name_alike"
        "The catalogue has a listing of this studio whose name is written almost like this product's: one letter differs, or a long vowel (“o” and “ou”). It may be the same figure. Open the listing, compare, and choose."
      when "studio_alike"
        "The catalogue has a listing that shares part of this product's title, and its studio is written almost like “#{verdict.known_as || verdict.compared_as || product.vendor}”, or stands in another place of the title. " \
          "It may be the same studio. Open the listing, compare, and choose."
      when "title_order"
        "A listing of this studio names “#{verdict.franchise}”, which this title has at the beginning, where the franchise belongs. Perhaps the title has the figure and the franchise the wrong way round. " \
          "Open the listing, compare, and choose."
      when "franchise_card"
        "The catalogue has a listing of this studio that names the series (“#{verdict.franchise}”) and no figure. It may sell several figures of the series, each as an option. " \
          "Open the listing and look whether this figure is one of them. If it is, choose the listing, or leave this product out if another figure of the series has the listing already: a listing belongs to one product only. " \
          "If it is not, say that the supplier no longer lists it."
      when "unnamed_card"
        "The catalogue has a listing whose title does not say in Latin letters which figure it shows, so it could be this one. Open the listing, look at its picture, and choose."
      when "studio_unknown"
        safe_join([ "The catalogue has never shown a listing under the studio name “#{verdict.known_as || product.vendor}”. Either the supplier removed everything of this studio, or it writes the name differently. " \
                    "If you know that the supplier no longer lists this figure, say so. To say it once for all products of this studio, or to name the studio as the supplier writes it, open ", vendors_page(product), ". If you are not sure, leave it undecided." ])
      when "new_in_shop"
        first = product.first_read_at ? safe_join([ "was first read from the shop ", timestamp(product.first_read_at), ", after" ]) : "was not in a reading of the shop before"
        safe_join([ "This product ", first, " the catalogue's two readings began. Its listing may be so new that those readings could not find it, so the app does not call it “no longer listed”. " \
                                            "Decide yourself, or wait for the next two complete readings of the catalogue." ])
      end
    end
  end
end
