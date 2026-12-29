require "digest"

module OlderProducts
  # The class of each older product of the shop, compared with the
  # supplier's catalogue (#51, the revised plan of 2026-12-23, section (a);
  # docs/SHOPIFY.md, "The older products and the supplier's catalogue").
  # Worked out anew each time from what it is given: the products of the
  # complete reading of the shop, the catalogue's cards, and what a person
  # said. It stores nothing and asks no model, the shop or the supplier; what
  # a model answered before it reads like a picture's fingerprint.
  #
  #   not_suppliers     a person said so of the product's vendor
  #   left_out          a person left the product out
  #   still_listed      exactly one card of the catalogue fits the title (Fit),
  #                     that card fits no other product of the shop and
  #                     belongs to none, and the later walk saw it too; or a
  #                     person said which card it is. Other cards of the
  #                     studio that are near and do not fit hold nothing back
  #                     (#162): such a card and the shop's title do not say
  #                     the same. The one exception: the fitting card can no
  #                     longer be bought, and a near one that can names the
  #                     whole figure (#passed_over?): near_cards. Or exactly
  #                     two cards fit, a pre-order and an in-stock listing of
  #                     the same statue (#pair): the in-stock one is the card.
  #                     Or one card shows the product's picture, and nothing in
  #                     the two titles speaks against it (#by_picture); or a
  #                     model takes one card for the same statue (#by_model)
  #   no_longer_listed  the catalogue has shown the studio, no card it shows
  #                     of that studio is near the name, and none leaves a
  #                     doubt (Fit.doubt); or a person said that none of the
  #                     cards is the product, or that the supplier lists
  #                     nothing of its studio (#nothing_listed?)
  #   not_clear         everything else
  #
  # What may later set a stock to 0 is no_longer_listed, so in doubt the
  # answer is not_clear. The code says no_longer_listed only
  #   * on a basis (Catalogue#basis?: two complete walks of the last 30
  #     days); without one the code says nothing of any product;
  #   * of a title that has the form, whose vendor is the studio it names.
  #     Where the two differ and the catalogue knows exactly one of them, the
  #     product is compared as that studio's (#162), and stays not_clear
  #     where the comparison finds nothing;
  #   * of a studio a walk has ever kept a card of under this spelling: a
  #     studio the catalogue never showed may be spelled differently there;
  #   * where no card leaves a doubt: a name spelled alike, the name under a
  #     studio spelled alike, a card of the studio that does not say which
  #     figure it shows or names the franchise alone, or a title of the shop
  #     written the wrong way round.
  #     A card whose studio cannot be read either is a doubt about every
  #     product or about none: it is none, and the page names those cards
  #     (#unreadable);
  #   * of a product a reading of the shop found before the older walk
  #     began: one first read later may be of a listing newer than the
  #     walks, which no card shows yet.
  #
  # The pictures are asked after the titles (#165; SamePictures, #by_picture),
  # where both sides were read. A picture tells the figure, never its version
  # or size, and one that was not found says nothing. So a picture settles
  # towards still_listed only, and where it speaks against what the titles
  # settled, the product is not_clear:
  #   picture_elsewhere     the title fits one card, the picture is on another
  #   picture_found         the titles would say no_longer_listed, or no more
  #                         than a doubt, and a card shows the picture
  #   picture_several       several cards show the product's pictures
  #   picture_name          the card with the picture and the shop's title share
  #                         a word of the name, and each names what the other does not
  #   picture_version       a version, a number, a size or a kind stands in one
  #                         title only
  #   picture_taken         the card may be another product's
  #   picture_other_studio  the card is of a studio the product is not compared with
  # A word of a person, about the product or its vendor, is never changed by one.
  #
  # After the pictures come the answers of a model a person had asked (#165;
  # ModelAnswers, #by_model), for what titles and pictures left open. They
  # too settle towards still_listed only (same_statue), and only where the
  # titles do not speak against it: the class is worked out by the code here,
  # and an answer that a listing is another statue gives none.
  #
  # A person's word stays as it was written, and counts while what it rested
  # on is still so. It no longer counts, and the product is not_clear with
  # the reason, where
  #   title_changed  the title or the vendor was changed in the shop since
  #                  (by its letters and digits: spacing, case and
  #                  punctuation are no change);
  #   card_gone      the card that was chosen is no longer shown by the
  #                  catalogue;
  #   card_taken     that card was chosen for another product as well, or
  #                  the import linked its listing to another product;
  #   card_renamed   the supplier gave that card another title since;
  #   new_card       a card of the studio is near the name that was not
  #                  among those the person was shown, or had another title
  #                  then. For "none of these" a card that leaves a doubt
  #                  counts as well, but for one the rules before #162 did
  #                  not show and that was there already (#overlooked?);
  #   no_basis       the catalogue has no basis now.
  # A product that was taken in for its stock and follows a new in-stock
  # listing since its pre-order closed (#170; Imports::Successors) is that
  # listing, while the catalogue shows it (followed): the import reads it,
  # so the join leads, whoever made it. A word about a card given before the
  # join is kept and no longer counts; one given after it does, for the class
  # alone, and moves no stock. Where the join is undone, the word before it
  # counts again.
  #
  # A product left out, and a vendor that is not this supplier's, rest on
  # nothing of the catalogue and stay whatever changes.
  #
  # Two further words are about a vendor (#162, as built; VendorDecision), and
  # a word about the product comes before both, also one that lapsed:
  #   known_as        the vendor is that studio at the supplier: its products
  #                   are compared as that studio's, by every rule above but
  #                   one: the code never says "no longer listed" of them
  #                   (not_at_studio), a person does, product by product
  #   nothing_listed  the supplier lists nothing of the studio. It is asked last,
  #                   where the reason would be studio_unknown, so no card that
  #                   is near or leaves a doubt is passed over by it, and it
  #                   says nothing without a basis (#nothing_listed?)
  class Classes
    CLASSES = %w[still_listed no_longer_listed not_clear left_out not_suppliers].freeze
    # Why a card leaves a doubt (Fit.doubt), the one that says most first.
    DOUBTS = %i[name_alike studio_alike title_order franchise_card unnamed_card].freeze
    # The reasons that say of the one card that fits why it does not count: a picture on that card adds nothing to them.
    FITTING_HELD_BACK = %w[card_for_several card_taken card_missed].freeze
    # So many listings stand open beside a product that is not clear; the others are folded (#162).
    OPEN = 3

    # A product of the shop as the reading found it. kept: the import keeps
    # the stock of one of its variants. linked: the import knows which
    # listing it is. Compared is an older product the import does not know:
    # neither kept nor linked. first_read_at: ShopProductSighting.
    Product = Data.define(:id, :title, :vendor, :kept, :linked, :first_read_at) do
      def compared = !kept && !linked
    end

    # klass, and why (reason). by: "code", or "person" where a word of a
    # person gives the class. candidates: the cards near the name, those
    # that fit first, then those that leave a doubt. card: the card the
    # product is, where it is still listed. decision: the product's latest word, also where it no longer
    # counts (lapsed). vendor_decision: the word about its vendor that
    # stands, also where it says nothing of this product. others: the other products of the shop the card fits. unseen:
    # the IDs of the candidates the person was not shown as they are now.
    # basis: whether the catalogue has one, so that a card can be chosen.
    # pre_order: the other card where the code chose the in-stock one of a pair.
    # speaks: what in the two titles speaks against the card with the product's
    # picture (Fit::Against), and size: a card with that one's words and
    # another size, for picture_version.
    # classes: the comparison the verdict is of. candidates and fitting are
    # worked out when they are asked for: a page shows those of 50 products.
    Verdict = Data.define(:product, :klass, :reason, :by, :basis, :card, :decision, :vendor_decision, :others, :unseen, :pre_order, :speaks, :size, :classes) do
      # The last of them are of a studio the vendor was once said to be (Classes#former).
      def candidates = %w[not_suppliers left_out].include?(klass) ? [] : classes.candidates(product)
      def fitting = classes.fits(product).map(&:external_id)
      # The cards the page sets beside the product: the one it is, with the pre-order that found it and those that may be bought in its place, else the candidates.
      def shown_cards = klass == "still_listed" ? [ card, (pre_order if by_look?), *on_sale_beside ].compact : candidates
      # The other cards of the studio that are near, beside the card the code found; beside one found by its look every other candidate, since "no longer listed" can be said of it.
      def beside = by_code? ? (by_look? ? candidates : classes.near(product)) - [ card, pre_order, *on_sale_beside ] : []
      # Of a card found by the picture, or by the model, that can no longer be bought: the other listings that can and name the whole figure.
      def on_sale_beside = by_look? ? classes.on_sale_beside(product, [ card, *pre_order ]) : []
      # Whether a picture the product has in the shop was not read yet, or not answered.
      def picture_unread? = classes.picture_unread?(product)
      # Whether a person may say that the supplier no longer lists it: where the code cannot tell, and where it took a card by its look, which can be wrong. Not of one taken in for its stock: a person confirmed that listing.
      def none_offered? = basis && (klass == "not_clear" || (by_look? && !classes.taken_in?(product)))
      # The code found the card by the product's picture.
      def by_picture? = reason == "same_picture"
      # The code found the card by a model's answer (Classes#by_model).
      def by_model? = reason == "same_statue"
      # The titles do not say quite the same, and the page says so.
      def by_look? = by_picture? || by_model?
      # The words that stand in one of the two titles only (Fit.one_sided), [ the listing's, the product's ]: they keep a model's yes from counting.
      def one_sided(card) = classes.one_sided(product, card)
      # The words of the product's name a listing found by its look does not have: that does not keep it from counting, and the page says it.
      def name_beyond(card) = by_look? ? classes.name_beyond(product, card) : []
      # What the model said of a listing beside the product, where that still holds (ModelComparison), or nil.
      def model_answer(card) = classes.model_answer(product, card)
      # Whether the model takes every listing beside the product for another statue (Classes#others_by_model?).
      def others_by_model? = classes.others_by_model?(product)
      # Whether a model may be asked about it: the code leaves it open, no person decided about it, and it is not taken in: then the import knows its listing.
      def open_to_the_model? = klass == "not_clear" && basis && decision.nil? && !classes.taken_in?(product)
      # The cards of the page that show a picture of the product, or did, and whether that picture says nothing, since many show it.
      def pictured = classes.pictured(product)
      def common_picture? = classes.common_picture?(product)

      # [ the listings that stand open beside a product that is not clear, those folded below them ]
      # (#162): the first OPEN, every one that shows its picture unless very many show it, and one a person was not shown.
      def cards_in_view
        seen = shown_cards.first(OPEN).to_set(&:external_id) | unseen
        seen |= pictured.map(&:external_id) unless common_picture?
        shown_cards.partition { |card| seen.include?(card.external_id) }
      end
      # The studio the product is compared as, where the vendor and the studio its title names differ; or nil.
      def compared_as = classes.compared_as(product)
      # The studio a person said the vendor is at the supplier, where the product is compared as that one; or nil.
      def known_as = (vendor_decision.known_as if vendor_decision&.known_as? && classes.studio(product) == vendor_decision.known_as)
      # Those of its candidates that are only there because the vendor was once said to be their studio.
      def former = classes.former(product)
      # The studio a person ever said the vendor is, of which a card is that this decision was not shown; or nil.
      def unseen_studio = classes.said_studio(product, unseen)
      # Why "the supplier lists nothing of this studio" does not count for the product (Classes#nothing_listed_ended), or nil.
      def nothing_listed_ended = classes.nothing_listed_ended(product)

      # { a card's ID => the other product of the shop it is the card of }, where that is known of every card beside the product (Classes#others_cards); else empty.
      def others_cards = classes.others_cards(product)

      # Who has a card already, so that it cannot be chosen for this product (Owner), or nil.
      def owner(card) = classes.owner(card, product)

      def lapsed? = klass == "not_clear" && decision.present?
      def decided? = by == "person"
      # The code found the card.
      def by_code? = klass == "still_listed" && !decided?

      # What the page showed of the product: a save that finds another
      # signature leaves the row alone.
      def signature
        Digest::SHA256.hexdigest([ product.id, product.title, product.vendor, klass, reason, card&.external_id, *pictured.map(&:external_id).sort, *candidates.map { |card| [ card.external_id, card.title ].join(" ") }.sort, decision&.id, *vendor_decision&.id, *others_cards.map { |card, other| [ card, other.id ].join(" ") }.sort, *candidates.filter_map { |card| model_answer(card)&.asked_digest }.sort ].join("\n"))[0, 24]
      end

      # What the shop's title has before the name.
      def franchise = Fit.subject(title: product.title, vendor: product.vendor).franchise

      # The candidates as a decision keeps them: what the person was shown.
      # model: the page said that the model takes each of them for another statue (OlderProductDecision.after_hint).
      def shown = candidates.map { |card| { "id" => card.external_id, "title" => card.title, **(others_by_model? ? { "model" => "another" } : {}) } }
    end

    # The product of the shop a card belongs to: by "person", whose word
    # named the card for it, or by "import", which linked the listing. title:
    # nil where the reading of the shop does not have that product.
    Owner = Data.define(:id, :title, :by)
    # The listing a product follows by a join (its ID at the supplier), and since when.
    Followed = Data.define(:external_id, :at)

    attr_reader :catalogue

    # linked: { a listing's ID at the supplier => the shop's ID of the
    # product } for the listings the import linked to a product of the shop.
    # followed: { the shop's ID of a product => Followed }, of those taken in
    # for their stock that follow a successor listing.
    # franchises: { a name the directory knows, as Imports::Names.title_key
    # writes it => the names of its characters }.
    # history: every row that said which studio a vendor is, or that the supplier lists nothing of it (VendorDecision.history).
    # pictures: which card shows a picture of which product (SamePictures).
    # answers: what a model said of a product and a card (ModelAnswers).
    def initialize(products, catalogue:, vendors: VendorDecision.current, history: VendorDecision.history, decisions: OlderProductDecision.latest, linked: nil, followed: nil, franchises: nil,
                   pictures: SamePictures.new(catalogue.supplier, shown: ->(id) { catalogue.card(id) }),
                   answers: ModelAnswers.new(catalogue.supplier, products: products.index_by(&:id), shown: ->(id) { catalogue.card(id) }))
      @products = products
      @catalogue = catalogue
      @vendors = vendors
      @history = history.group_by { |word| vendor_key(word.vendor) }
      @decisions = decisions
      @linked = linked
      @followed = followed
      @pictures = pictures
      @answers = answers
      @franchises = franchises
    end

    # { the shop's ID of a product => Verdict }, of the compared products.
    def verdicts = @verdicts ||= @products.select(&:compared).to_h { |product| [ product.id, verdict_of(product) ] }

    # Of one product: a save asks for the products of its page, not for all.
    def [](id) = by_id[id]&.then { |product| verdict_of(product) if product.compared }
    def ids(klass) = verdicts.select { |_, verdict| verdict.klass == klass }.keys
    def ids_for(reason) = verdicts.select { |_, verdict| verdict.reason == reason }.keys
    def counts = CLASSES.index_with { |klass| verdicts.count { |_, verdict| verdict.klass == klass } }
    # { why a product is not clear => how many }
    def reasons = verdicts.values.select { |verdict| verdict.klass == "not_clear" }.map(&:reason).tally

    # The older products the import knows which listing they are: not compared here.
    def known_to_import = @products.count { |product| product.linked && !product.kept }

    # A hint, and no class (#165; docs/SHOPIFY.md, "Every listing is another
    # product's"): { a card's ID => the other product of the shop it is the card
    # of }, for a product that would be "no longer listed" but for the cards
    # beside it, and only where all of this is known of every one of them;
    # else empty. That other product alone fits the card by its title, is
    # still listed by the code with this very card, and alone shows its
    # picture on it, on the picture the card has now, which is no common one;
    # the card names one size at most and is still shown by the catalogue; and it is there for a word of
    # the title, not for a name spelled alike, the franchise or a title that
    # does not say its figure. Of the product itself every picture was read
    # and can be compared, and no listing shows or showed one. All that does
    # not prove another statue: the page says it, and a person decides.
    def others_cards(product)
      (@others_cards ||= {})[product.id] ||= begin
        cards = hinted?(product) ? candidates(product) : []
        others = cards.index_with { |card| holder(card, product) }
        others.any? && others.values.all? ? others.transform_keys(&:external_id) : {}
      end
    end

    # The products of which that is known.
    def ids_of_others_cards = verdicts.keys.select { |id| others_cards(by_id[id]).any? }

    # Nothing of a product taken in: a person or a join said which listing it is, whatever a model said before.
    def model_answer(product, card) = (@answers.of(product.id, card.external_id) unless taken_in?(product))

    def one_sided(product, card) = Fit.one_sided(card.reading, subjects.fetch(product.id))
    def name_beyond(product, card) = Fit.name_beyond(card.reading, subjects.fetch(product.id))

    # Whether the import linked the product to a listing: it was taken in for its stock, and may follow another listing since.
    def taken_in?(product) = (@taken_in ||= linked.invert).key?(product.id)

    # A hint, and no class (owner, 2026-12-29, on #165): a product that needs
    # clarification, and the model takes every listing beside it for another
    # statue. A person confirms that with one click.
    def others_by_model?(product)
      verdict = verdict_of(product)
      verdict.open_to_the_model? && candidates(product).any? && candidates(product).all? { |card| model_answer(product, card)&.another? }
    end

    def ids_of_others_by_model = verdicts.keys.select { |id| others_by_model?(by_id[id]) }

    # The product another word names this card for, or the import linked its
    # listing to, or nil. The product itself is none: one taken in for its
    # stock is linked to its listing and still compared.
    def owner(card, product)
      holder = linked[card.external_id]
      return Owner.new(id: holder, title: by_id[holder]&.title, by: "import") if holder && holder != product.id

      other = (chosen.fetch(card.external_id, []) - [ product.id ]).first
      Owner.new(id: other, title: by_id.fetch(other).title, by: "person") if other
    end

    # The cards the catalogue shows whose studio cannot be read: any of them
    # may be any product's listing, so the page names them for a person.
    def unreadable = @unreadable ||= @catalogue.unreadable(subjects.values.flat_map(&:keys).uniq)

    # The cards a person is shown beside a product: those that show a picture
    # of it, whatever their studio; then the near ones, of which those that fit
    # come first and those that name the whole figure next; then those that
    # leave a doubt, by their titles; then those of a studio the vendor was
    # once said to be.
    def candidates(product)
      subject = subjects.fetch(product.id)
      named, others = (near(product) - fits(product)).partition { |card| Fit.named?(card.reading, subject) }
      (pictured(product) + fits(product) + named + others + by_title(doubts(product).map(&:first)) + former(product)).uniq(&:external_id)
    end

    # The cards that show a picture of the product, or did. Where that picture
    # says nothing (SamePictures#telling?), only beside a product nothing else
    # stands beside: it is not called "no longer listed" past them.
    def pictured(product)
      (@pictured ||= {})[product.id] ||= begin
        cards = @pictures.cards(product.id)
        ids = cards.select { |_, telling| telling }.keys
        ids = cards.keys if ids.empty? && cards.any? && (near(product) + doubts(product)).empty?
        by_title(ids.map { |id| @catalogue.card(id) })
      end
    end

    # Where a card that counts can no longer be bought: the near ones that can
    # and name the whole figure. Beside a card found by its picture these are
    # pre-orders, which hold it back no more (#may_be_followed?). cards: the
    # one that counts, and its pre-order.
    def on_sale_beside(product, cards)
      return [] unless not_on_sale?(cards.first)

      (near(product) - cards).select { |other| !other.sold_out? && Fit.named?(other.reading, subjects.fetch(product.id)) }
    end

    # Whether the product has a picture in the shop that was not read, or not answered: it was compared with no listing's then.
    def picture_unread?(product) = @pictures.product_unread?(product.id)

    def common_picture?(product) = pictured(product).any? && @pictures.telling(product.id).empty?

    # The cards that are near the product, or leave a doubt, only under a
    # studio a person once said its vendor is, though that word was changed or
    # taken back since. The code compares nothing with them. A person is shown
    # them, and no "no longer listed" of a person passes over them: the word
    # about the vendor may go, the listing is there all the same.
    def former(product) = (@former ||= {})[product.id] ||= begin
      shown = (near(product) + doubts(product).map(&:first)).to_set(&:external_id)
      by_title(former_subjects(product).values.flat_map { |subject| beside(subject).map(&:first) }.uniq(&:external_id).reject { |card| shown.include?(card.external_id) })
    end

    # The studio a person ever said the product's vendor is, the one that stands first, that one of these cards is of; or nil.
    def said_studio(product, card_ids)
      cards = candidates(product).select { |card| card_ids.include?(card.external_id) }
      [ said_of(product), *said_ever(product).keys ].compact.find { |name| cards.any? { |card| Fit.of?(card.reading, Imports::Names.studio_key(name)) } }
    end
    # The cards the catalogue shows of the product's studio that are near its name: those that fit first, then by their titles.
    def near(product) = compared(product).first
    def fits(product) = compared(product).last

    # [ the in-stock listing, the pre-order ] where exactly these two cards fit
    # a product and are of the same statue, or nil. In stock always comes
    # before pre-order for the same statue (owner, 2026-12-27, on #162),
    # whether the pre-order is open or closed, whichever is newer, and also
    # while the in-stock one is sold out. As built, the state is what the tag a
    # card begins with says (Fit.state), and the two have to say the same words
    # and the same scales beyond "with LED" and "Licensed" (Fit.same?). Not of a product that was taken in with the pre-order: a
    # person confirmed that listing, and the import reads it.
    def pair(product)
      cards = fits(product).sort_by { |card| card.reading.state.to_s }
      cards if pair?(cards, subjects.fetch(product.id)) && linked[cards.last.external_id] != product.id
    end

    # The studio a product is compared as, or nil.
    def studio(product) = subjects.fetch(product.id).studio

    # The studio the catalogue knows, where a product's vendor and the studio its title names differ and it knows exactly one of them.
    def compared_as(product) = subjects.fetch(product.id).then { |subject| subject.studio if subject.studio && differ?(subject) }

    # Why a person's word that the supplier lists nothing of the vendor's studio
    # does not count for a product whose studio the catalogue never showed, or
    # nil (also without such a word):
    #   :not_shown  the product was not among those the page showed with it;
    #   a card      first seen since then that may be of this studio
    #               (#appeared), or one of a studio the vendor was once said
    #               to be (#former).
    def nothing_listed_ended(product)
      word = standing_word(product)
      return unless word&.nothing_listed?

      if word.shown?(product.id)
        former(product).first || appeared(product, word.created_at)
      else
        :not_shown
      end
    end

    # The card a person has to be shown before the supplier is said to list
    # nothing of a product's studio, or nil: the one that ended that word for
    # the product, whether the word still stands or not, or came since it was
    # first said of the vendor; or one that has the studio's name anywhere.
    def listing_like(product)
      words = said_before(product).select(&:nothing_listed?)
      word = words.reverse.find { |one| one.shown?(product.id) } || words.first
      (appeared(product, word.created_at) if word) || @catalogue.naming(subjects.fetch(product.id).key)
    end

    # The studios of the catalogue that may be the one of these products: a
    # part of a collaboration, or one written almost alike (Fit.alike?). To
    # offer to a person, never to compare with by code. The parts first, then
    # those written most like it: the page shows the first few of them.
    def studios_like(products)
      found = products.map { |product| subjects.fetch(product.id) }.uniq { |subject| [ subject.studios, subject.keys ] }
      own = products.map { |product| Imports::Names.studio_key(product.vendor) }
      parts = found.flat_map(&:keys)
      @catalogue.studios.values.select { |studio| own.exclude?(studio.key) && found.any? { |subject| like?(studio, subject) } }
                .sort_by { |studio| [ parts.include?(studio.key) ? 0 : 1, own.map { |key| DidYouMean::Levenshtein.distance(key, studio.key) }.min, studio.name ] }
    end

    private

    # Whether these are a pre-order and an in-stock listing that say the same.
    def pair?(cards, subject) = cards.map { |card| card.reading.state.to_s }.sort == %w[in_stock pre_order] && Fit.same?(*cards.map(&:reading), subject)

    def like?(studio, subject) = subject.keys.include?(studio.key) || Fit.alike?(Fit.read(studio.name), subject)

    # The first card seen after a time that may be of the product's studio, or
    # nil: it names the studio, or a part of the collaboration, anywhere in its
    # title, or its studio is written alike (Fit.alike?). Not one that is so
    # only by a studio the catalogue had by then: a person was offered that one.
    def appeared(product, time)
      subject = subjects.fetch(product.id)
      (@appeared ||= {}).fetch([ time, subject.studios, subject.keys ]) do |asked|
        known = ->(key) { @catalogue.studios[key]&.first_seen_at&.then { |at| !at.after?(time) } }
        keys = subject.keys.reject(&known)
        @appeared[asked] = @catalogue.met_since(time).find do |card|
          Fit.names_studio?(card.reading, keys) || (!known.(@catalogue.studio_key(card)) && (Fit.alike?(card.reading, subject) || alike_studio?(card, subject)))
        end
      end
    end

    def alike_studio?(card, subject) = @catalogue.studios[@catalogue.studio_key(card)]&.then { |studio| like?(studio, subject) }

    def vendor_key(vendor) = Imports::Names.title_key(vendor)

    # What was ever said of the product's vendor (VendorDecision.history), however the shop spaced or punctuated its name then.
    def said_before(product) = @history.fetch(vendor_key(product.vendor), [])

    # The studio the vendor is said to be now, or nil.
    def said_of(product) = standing_word(product)&.then { |word| word.known_as if word.known_as? && product.vendor.present? }

    # { each studio the vendor was ever said to be => when that was said first }
    def said_ever(product) = said_before(product).select(&:known_as?).reverse.to_h { |word| [ word.known_as, word.created_at ] }

    # { each studio the vendor was once said to be and is not now => what the product's title says under it }
    def former_subjects(product) = (@former_subjects ||= {})[product.id] ||= (said_ever(product).keys - [ said_of(product) ]).index_with { |name| subject_of(product, name) }

    def by_title(cards) = cards.sort_by { |card| [ card.title.to_s, card.external_id ] }

    # Whether the product is compared as the studio a person said its vendor is at the supplier.
    def compared_by_word?(product) = standing_word(product)&.then { |word| word.known_as? && studio(product) == word.known_as } || false

    # Whether that word gives the product its class.
    def nothing_listed?(product) = standing_word(product)&.nothing_listed? && nothing_listed_ended(product).nil?

    # The word about a product's vendor, unless it took the one before back.
    def standing_word(product) = @vendors[product.vendor]&.then { |word| word unless word.taken_back? }

    def verdict_of(product) = (@worked_out ||= {})[product.id] ||= verdict(product) { by_code(product) }

    # The same before any answer of a model.
    def before_the_model(product) = (@before_the_model ||= {})[product.id] ||= verdict(product) { by_titles(product).then { |titles| by_picture(product, titles) || titles } }

    # What the words of persons say of a product, and the block where none of them gives a class.
    def verdict(product)
      return build(product, "not_suppliers", :vendor, by: "person") if standing_word(product)&.not_suppliers?

      decision = standing(product)
      return build(product, "left_out", :left_out, by: "person", decision: decision) if decision&.left_out?
      return build(product, "not_clear", :no_basis, decision: decision) unless @catalogue.basis?
      unless decision
        card = followed[product.id]&.then { |join| @catalogue.card(join.external_id) }
        return card ? build(product, "still_listed", :followed, card: card) : yield
      end

      lapse = lapse_of(decision, product)
      if lapse
        build(product, "not_clear", lapse, decision: decision, unseen: unseen(decision, product))
      elsif decision.card?
        build(product, "still_listed", :decided, by: "person", decision: decision, card: @catalogue.card(decision.card_external_id))
      else
        build(product, "no_longer_listed", :decided, by: "person", decision: decision)
      end
    end

    def by_code(product)
      titles = by_titles(product)
      by_picture(product, titles) || by_model(product, titles) || titles
    end

    # "Still listed" by a model's answer (owner, 2026-12-29, on #165), or nil:
    # the model is one more witness for the figure, asked after the titles and
    # the pictures left the product open, and never against them. Exactly one
    # card beside the product got a "yes" that counts (ModelComparison#same?),
    # or a pre-order and an in-stock listing that say the same (#pair?).
    #
    # As built, the careful side beyond the owner's words: the model was asked
    # about every card beside the product and took each other one for another
    # statue (ModelComparison#another?). So one it was not asked about, was not
    # sure of, or takes for the statue with a difference holds the product
    # back, and so does an in-stock listing it takes for another statue than
    # the pre-order that says the same. The card is one of those that fit the
    # title, where any does. No card shows a picture of the product. And
    # everything that is asked of a card with the product's picture besides
    # the picture is asked of this one, and more (#of_product?).
    #
    # Nothing else follows from an answer here: a "no" is a hint (#others_by_model?).
    def by_model(product, titles)
      return if titles.klass != "not_clear" || titles.reason == "title_form" || @pictures.telling(product.id).any?

      same, others = candidates(product).partition { |card| model_answer(product, card)&.same? }
      return if same.empty? || !others.all? { |card| model_answer(product, card)&.another? }
      return if fits(product).any? && !fits(product).intersect?(same)

      statue = counting(same, product)&.compact if same.one? || pair?(same, subjects.fetch(product.id))
      return unless statue && statue.to_set == same.to_set && of_product?(statue, product)

      build(product, "still_listed", :same_statue, card: statue.first, pre_order: statue[1])
    end

    # Whether nothing speaks against a card that a model takes for the product,
    # and its pre-order: what #by_card_shown asks, and more, since the model saw
    # another picture and not the same one:
    #   * a size stands in both titles or in none;
    #   * no word stands in one of them only, but for a plain word of the name
    #     in the shop's (Fit.one_sided, Fit.name_beyond): a model misses exactly
    #     what only a title says;
    #   * the model takes the card for no other product, and every other one it
    #     may be the listing of has its answer (#asked_beside?);
    #   * the card shows no picture of a product that is compared no more,
    #     since its stock was taken over (#170).
    def of_product?(statue, product)
      subject = subjects.fetch(product.id)
      (statue - of_figure(product)).empty? &&
        statue.all? { |one| Fit.same_name?(one.reading, subject, repeats: repeats?(subject)) && Fit.against(one.reading, subject, title: one.title).any? == false && one.reading.scales.any? == subject.scales.any? && Fit.one_sided(one.reading, subject).all?(&:empty?) } &&
        other_size(statue.first, product).nil? && others_of(statue, product).empty? && statue.none? { |one| owner(one, product) || @pictures.products(one.external_id, but: product.id).any? || @answers.products(one.external_id, but: product.id).any? } &&
        !@catalogue.doubtful?(statue.first) && all_read?(statue, product) && !may_be_followed?(statue.first, statue, product) && asked_beside?(statue, product)
    end

    # Whether the model took these cards for another statue than each other
    # product they may be the listing of by the figure's name: one that would
    # be open without a model. Until it was asked about that one, which of the
    # two the listing is is not known; and one it cannot be asked about, or was
    # not sure of, is decided by a person first.
    def asked_beside?(statue, product)
      statue.all? { |card| open_beside.fetch(card.external_id, []).all? { |other| other.id == product.id || model_answer(other, card)&.another? } }
    end

    # { a card's ID => the products that are not clear before any answer and whose
    # figure it names }, those taken in aside: the import knows their listing.
    # Once for all products: each of them asks.
    def open_beside
      @open_beside ||= @products.each_with_object({}) do |one, found|
        next unless one.compared && !taken_in?(one) && before_the_model(one).klass == "not_clear"

        of_figure(one).each { |card| (found[card.external_id] ||= []) << one }
      end
    end

    # The other products of the shop one of these cards fits, or that have its picture.
    def others_of(statue, product)
      statue.flat_map { |one| also_fits(one, product) + @pictures.products(one.external_id, but: product.id).filter_map { |id| by_id[id] } }.uniq(&:id)
    end

    # Whether every picture of the product and of the cards beside it was read, or cannot be.
    def all_read?(statue, product) = @pictures.product_read?(product.id) && (statue + near(product) + doubts(product).map(&:first)).all? { |one| @pictures.card_read?(one) }

    # What the pictures make of a product after its titles (#165), or nil where
    # they add nothing. Every way out that is not one of the two "still
    # listed" conditions below ends in "not clear".
    def by_picture(product, titles)
      return if titles.decided? || pictured(product).empty? || titles.reason == "title_form"
      # Nothing sets a stock to 0 past a picture, also past one that many listings show.
      return unnamed(product, pictured(product)) if titles.klass == "no_longer_listed"

      cards = @pictures.telling(product.id).map { |id| @catalogue.card(id) }
      return if cards.empty?

      fitting = titles.klass == "still_listed" ? [ titles.card, titles.pre_order ].compact : fits(product)
      if fitting.any?
        return (build(product, "not_clear", :picture_elsewhere) if @pictures.product_read?(product.id) && fitting.all? { |card| @pictures.card_read?(card) }) unless cards.intersect?(fitting)
        return if titles.klass == "still_listed" || FITTING_HELD_BACK.include?(titles.reason)
      end
      by_card_shown(product, titles, (cards + cards.flat_map { |card| @pictures.like(card.external_id) }.map { |id| @catalogue.card(id) }).uniq(&:external_id))
    end

    # cards: every card with a picture of the product, and every one with a picture of such a card.
    def by_card_shown(product, titles, cards)
      subject = subjects.fetch(product.id)
      return build(product, "not_clear", :picture_several) unless cards.one? || pair?(cards, subject)

      card, pre_order = counting(cards, product)
      return unless card

      statue = [ card, *pre_order ]
      return unnamed(product, statue) if (statue - of_figure(product)).any?

      return build(product, "not_clear", :picture_name) unless statue.all? { |one| Fit.same_name?(one.reading, subject, repeats: repeats?(subject)) }

      speaks = statue.map { |one| Fit.against(one.reading, subject, title: one.title) }.find(&:any?)
      size = other_size(card, product)
      return build(product, "not_clear", :picture_version, speaks: speaks, size: size) if speaks || size
      others = others_of(statue, product)
      return build(product, "not_clear", :picture_taken, others: others) if others.any? || statue.any? { |one| owner(one, product) }
      return build(product, "not_clear", :card_missed) if @catalogue.doubtful?(card)
      # A picture of either side that was not read yet may be the same as well: until then the titles decide.
      return unless all_read?(statue, product)
      return if may_be_followed?(card, statue, product) || taken_in_with_another?(card, product)

      build(product, "still_listed", :same_picture, card: card, pre_order: pre_order)
    end

    # A listing whose title does not say that it may be the product shows its
    # picture. One that very many show is no word about the listing's studio.
    def unnamed(product, cards)
      keys = subjects.fetch(product.id).keys
      return build(product, "not_clear", :picture_found) if common_picture?(product) || cards.any? { |card| keys.any? { |key| Fit.of?(card.reading, key) } }

      build(product, "not_clear", :picture_other_studio)
    end

    # The card that counts of those with the product's picture, and the
    # pre-order beside it: in stock always comes before pre-order for the same
    # statue (owner, 2026-12-27, on #162), and in-stock listings often have new
    # photographs. So where a pre-order shows the picture, the one in-stock
    # listing that says the same (Fit.same?) is the card. nil where there are
    # several, or where the tag of the card with the picture does not say
    # whether it is a pre-order and an in-stock listing says the same.
    def counting(cards, product)
      return cards.sort_by { |card| card.reading.state.to_s } if cards.many?

      card = cards.first
      twins = (near(product) + alike_studio(product) - cards).select { |other| Fit.same?(card.reading, other.reading, subjects.fetch(product.id)) }
      in_stock, pre_orders = %i[in_stock pre_order].map { |state| twins.select { |twin| twin.reading.state == state } }
      return [ card, (pre_orders.first if pre_orders.one?) ] if card.reading.state == :in_stock
      return [ card, nil ] if in_stock.empty?

      [ in_stock.first, card ] if in_stock.one? && card.reading.state == :pre_order
    end

    # The cards that may be the product by their titles as well: of its studio,
    # or of one written alike, and with a word of the figure's name.
    def of_figure(product)
      subject = subjects.fetch(product.id)
      (near(product) + alike_studio(product)).select { |card| Fit.names_figure?(card.reading, subject) }
    end

    def alike_studio(product) = doubts(product).filter_map { |card, doubt| card if doubt == :studio_alike }

    # A card with the same words and another size that may be the product's as
    # well: a picture does not tell which of the two it is.
    def other_size(card, product)
      subject = subjects.fetch(product.id)
      (near(product) - [ card ]).find do |other|
        Fit.same_words?(card.reading, other.reading, subject) && Fit.same_size?(other.reading, subject) &&
          card.reading.scales.any? && other.reading.scales.any? && card.reading.scales.sort != other.reading.scales.sort
      end
    end

    # Whether another listing may have followed the card, or stand before it,
    # that is no plain pre-order. Its picture says nothing then: about half of
    # the in-stock listings have new photographs. Any pre-order is left aside,
    # also one that can be bought while the card cannot: a pre-order nearly
    # always shows the picture the shop took, so one that shows another is
    # another statue. The page names it all the same (#on_sale_beside). One that names the whole figure
    # and can be bought, where the card cannot (#passed_over?); or one that
    # fits the title, where the card is a pre-order.
    def may_be_followed?(card, statue, product)
      others = (near(product) - statue).reject { |other| other.reading.state == :pre_order }
      return true if card.reading.state != :in_stock && others.intersect?(fits(product))

      not_on_sale?(card) && others.any? { |other| !other.sold_out? && Fit.named?(other.reading, subjects.fetch(product.id)) }
    end

    # Whether the product was taken in with another listing: a person confirmed that one, and the import reads it.
    def taken_in_with_another?(card, product)
      taken_in?(product) && @taken_in[product.id] != card.external_id
    end

    def by_titles(product)
      subject = subjects.fetch(product.id)
      return build(product, "not_clear", subject.problem) if subject.problem

      fitting = fits(product)
      if fitting.many?
        fitting = pair(product)
        return build(product, "not_clear", :several_cards) unless fitting
      end
      if fitting.any?
        # Of a pair the in-stock listing. The two are one statue: another product that fits or has either may be it.
        card = fitting.first
        others = fitting.flat_map { |one| also_fits(one, product) }.uniq(&:id)
        return build(product, "not_clear", :card_for_several, others: others) if others.any?
        return build(product, "not_clear", :card_taken) if fitting.any? { |one| owner(one, product) }
        return build(product, "not_clear", :card_missed) if @catalogue.doubtful?(card)
        return build(product, "not_clear", :near_cards) if passed_over?(fitting, product)

        return build(product, "still_listed", fitting.one? ? :one_card : :in_stock_first, card: card, pre_order: fitting[1])
      end
      return build(product, "not_clear", :near_cards) if near(product).any?
      return build(product, "not_clear", doubts(product).map(&:last).min_by { |doubt| DOUBTS.index(doubt) }) if doubts(product).any?
      without_cards(product)
    end

    # What the titles say of a product no card stands beside.
    def without_cards(product)
      subject = subjects.fetch(product.id)
      # Compared as the studio a person said the vendor is: a wrong pick must not say "no longer listed" of products nobody looked at.
      return build(product, "not_clear", :not_at_studio) if compared_by_word?(product)
      # The vendor is not the studio the title names: nothing says "no longer listed" of it.
      return build(product, "not_clear", :studio_differs) if differ?(subject)
      unless @catalogue.known?(subject.key)
        return nothing_listed?(product) ? build(product, "no_longer_listed", :nothing_listed, by: "person") : build(product, "not_clear", :studio_unknown)
      end
      return build(product, "not_clear", :new_in_shop) unless product.first_read_at && product.first_read_at < @catalogue.since

      build(product, "no_longer_listed", :no_card)
    end

    # Whether a product needs clarification only because of cards that share a word of its title (#others_cards), and none shows a picture of it.
    def hinted?(product)
      verdict = verdict_of(product)
      return false unless %w[near_cards studio_alike].include?(verdict.reason) && doubts(product).all? { |_, doubt| doubt == :studio_alike }

      without_cards(product).klass == "no_longer_listed" && @pictures.cards(product.id).empty? && @pictures.comparable?(product.id)
    end

    # The one other product of the shop a card is the card of, or nil (#others_cards).
    def holder(card, product)
      other = also_fits(card, product).first
      # A listing of several sizes may sell both.
      return if other.nil? || !other.compared || @catalogue.doubtful?(card) || card.reading.scales.many?

      # Of two products a card fits neither is that listing by code, and so not of this one and another.
      verdict = verdict_of(other)
      return unless verdict.by_code? && [ verdict.card, verdict.pre_order ].compact.include?(card)

      other if @pictures.products(card.external_id, but: product.id) == [ other.id ] && @pictures.shows_now?(card, other.id)
    end

    # Whether the card that counts can no longer be bought while a near one that
    # can names every word of the figure's name: the listing of today may say
    # more than the shop's title ("Mira" sold out, "Mira A version" in stock).
    # A button the app does not know counts against "still listed" on either
    # card; "Choose Options" is no word of being sold out. fitting: that card,
    # and the pre-order of its pair, which is no other version: in stock
    # comes before it also while sold out.
    def passed_over?(fitting, product)
      on_sale_beside(product, fitting).any?
    end

    def not_on_sale?(card) = card.sold_out? || card.button.nil?

    # Why a word no longer counts, or nil.
    def lapse_of(decision, product)
      return :title_changed unless same?(decision.product_title, product.title) && same?(decision.vendor, product.vendor)

      if decision.card?
        card = decision.supplier_id == @catalogue.supplier.id ? @catalogue.card(decision.card_external_id) : nil
        return :card_gone unless card
        return :card_taken if owner(card, product)
        return :card_renamed unless same_card?(decision.card_title, card.title)
      end
      :new_card if unseen(decision, product).any?
    end

    # The IDs of the cards beside the product that the person was not shown
    # under the title they have now. A card that only leaves a doubt says
    # nothing against the card a person chose.
    # Also asked are the cards of every studio the vendor was ever said to be:
    # a word about the vendor that is changed or taken back must not bring a
    # "none" back past a listing that ended it.
    def unseen(decision, product)
      titles = decision.candidates.to_h { |card| [ card["id"], card["title"] ] }
      [ [ said_of(product), subjects.fetch(product.id) ], *former_subjects(product) ].flat_map do |said, subject|
        cards = beside(subject)
        cards = cards.select { |_, doubt| doubt.nil? } if decision.card?
        cards.reject { |card, doubt| titles.key?(card.external_id) ? same_card?(titles[card.external_id], card.title) : overlooked?(card, doubt, decision, product, said, subject) }.map { |card, _| card.external_id }
      end.uniq
    end

    # [ [ a card that is near, nil ], [ one that is not and leaves a doubt, why ] ]
    def beside(subject) = compared_with(subject).first.map { |card| [ card, nil ] } + doubts_of(subject)

    # A card the catalogue had when the person decided and the page did not
    # show then, before #162: one that names the franchise alone, or one that
    # begins with a tag that hid its studio and shares no whole word with the
    # title. The word was given beside it, and stands as it did.
    def overlooked?(card, doubt, decision, product, said, subject)
      # Asked only since a person said, after the decision, which studio the vendor is: every card of that studio is new beside it.
      return false if card.first_seen_at > decision.created_at || said_ever(product)[said]&.after?(decision.created_at)

      doubt == :franchise_card || (card.reading.tag.any? && !card.reading.spellings.intersect?(looked_for(subject)))
    end

    # Whether two titles of a card say the same: the listing's state is no
    # part of it. A first tag the code does not know as a state is: a word
    # given before such tags were read as one (#162) goes on as it did.
    def same_card?(one, other)
      one, other = [ one, other ].map { |title| Fit.read(title) }
      [ one.tag, one.words, one.scales.sort ] == [ other.tag, other.words, other.scales.sort ]
    end

    def build(product, klass, reason, by: "code", decision: nil, card: nil, others: [], unseen: [], pre_order: nil, speaks: nil, size: nil)
      Verdict.new(
        product: product, klass: klass, reason: reason.to_s, by: by, basis: @catalogue.basis?, card: card,
        decision: decision, vendor_decision: standing_word(product), others: others, unseen: unseen,
        pre_order: pre_order, speaks: speaks, size: size, classes: self
      )
    end

    # The product's latest word, unless it took the one before back, or is
    # about a card and older than the join by which the product follows
    # another listing.
    def standing(product)
      decision = @decisions[product.id]
      decision unless decision.nil? || decision.taken_back? || (!decision.left_out? && followed[product.id]&.at&.after?(decision.created_at))
    end

    def same?(one, other) = Imports::Names.title_key(one) == Imports::Names.title_key(other)

    def by_id = @by_id ||= @products.index_by(&:id)
    def subjects = @subjects ||= @products.to_h { |product| [ product.id, subject_of(product) ] }

    # said: the studio a person said the vendor is.
    def subject_of(product, said = said_of(product))
      subject = Fit.subject(title: product.title, vendor: product.vendor, known_as: said)
      studio = known_studio(said || subject.vendor, subject.named_studio) if subject.problem == :studio_differs && subject.vendor.present?
      studio ? Fit.subject(title: product.title, vendor: product.vendor, studio: studio, known_as: said) : subject
    end

    # Which of a product's vendor (or the studio a person said it is at the
    # supplier) and the studio its title names the catalogue has ever shown,
    # where it is exactly one of the two. No list of vendors and no likeness
    # of names: the catalogue decides.
    def known_studio(vendor, named)
      known = [ vendor, named ].select { |studio| @catalogue.known?(Imports::Names.studio_key(studio)) }
      known.first if known.one?
    end

    def differ?(subject) = Imports::Names.studio_key(subject.vendor) != Imports::Names.studio_key(subject.named_studio)

    # [ the near cards, those of them that fit ]
    def compared(product) = compared_with(subjects.fetch(product.id))

    def compared_with(subject)
      @compared ||= {}.compare_by_identity
      @compared[subject] ||= begin
        rests = rests(subject.keys)
        near = @catalogue.cards(subject.keys).select { |card| Fit.near?(card.reading, subject, rests[card]) }
        repeats = near.any? && repeats?(subject)
        fit = near.select { |card| Fit.fits?(card.reading, subject, rests[card], repeats: repeats) }
        fit = by_title(fit)
        [ fit + by_title(near - fit), fit ]
      end
    end

    # [ [ a card that is not near and leaves a doubt, why (Fit.doubt) ] ]
    def doubts(product) = doubts_of(subjects.fetch(product.id))

    def doubts_of(subject)
      @doubts ||= {}.compare_by_identity
      @doubts[subject] ||= begin
        known = subject.franchise && franchises.key?(subject.franchise_key)
        cards = @catalogue.cards(subject.keys) + @catalogue.spelled(looked_for(subject))
        near = compared_with(subject).first.to_set(&:external_id)
        rests = rests(subject.keys)
        cards.uniq(&:external_id).reject { |card| near.include?(card.external_id) }
             .filter_map { |card| Fit.doubt(card.reading, subject, rests[card], franchise: known)&.then { |doubt| [ card, doubt ] } }
      end
    end

    # The words by which a card of any studio is found for a product.
    def looked_for(subject) = Fit.spellings(subject.spelled) | subject.tokens | [ subject.letters ]

    # { a card => its words beyond the studio (Fit.beyond) }: the same for every product of a studio.
    def rests(keys)
      (@rests ||= {})[keys] ||= Hash.new do |rests, card|
        rests[card] = keys.any? { |key| Fit.of?(card.reading, key) } ? rest(card, keys) : of_another[card]
      end.compare_by_identity
    end

    # On a card of another studio nothing is the studio's: one reading of it for all of them.
    def of_another = @of_another ||= Hash.new { |rests, card| rests[card] = rest(card, []) }.compare_by_identity
    def rest(card, keys) = Fit.remember([ :rest, card.title, keys ]) { Fit.beyond(card.reading, keys) }

    # The other products of the shop a card fits, those the import keeps or
    # knows included. A card fits products of its studio only.
    def also_fits(card, product)
      @by_studio ||= @products.group_by { |other| subjects.fetch(other.id).key }
      card.reading.prefixes.flat_map { |key| @by_studio.fetch(key, []) }.uniq(&:id).select { |other| other.id != product.id && fits(other).include?(card) }
    end

    # Whether the franchise the shop's title names may stand on a card as
    # well ("Alien Stage Till"). Not where it may be a figure's name: "Naruto
    # Sasuke" may be two figures. A figure's name is what another product of
    # the shop has as its name under that franchise, or what the directory of
    # franchises has as a character of it. Of a franchise of one word any
    # word of such a name counts ("Naruto Uzumaki"). One of several words is
    # the franchise (#162), unless a figure's whole name is the same.
    def repeats?(subject)
      return false unless subject.saga

      figures = figures_of(subject.franchise_key)
      subject.before.many? ? !figures.names.include?(subject.franchise_key) : !figures.words.intersect?(subject.before)
    end

    # The figures of a franchise, by its key: the words of their names, and each whole name's letters.
    Figures = Data.define(:words, :names)

    def figures_of(key)
      @named ||= subjects.values.group_by(&:franchise_key)
      (@figures ||= {})[key] ||= begin
        shop, directory = @named.fetch(key, []), franchises.fetch(key, [])
        Figures.new(words: (shop.flat_map(&:words) + directory.flat_map { |name| Shopify::Likeness.name_words(name) }).to_set,
                    names: (shop.map(&:letters) + directory.map { |name| Imports::Names.compact(name) }).to_set)
      end
    end

    # { a card's ID => the compared products whose latest word names it }
    def chosen
      @chosen ||= @products.select(&:compared).each_with_object({}) do |product, index|
        decision = standing(product)
        (index[decision.card_external_id] ||= []) << product.id if decision&.card? && decision.supplier_id == @catalogue.supplier&.id
      end
    end

    def franchises
      @franchises ||= begin
        characters = FranchiseCharacter.pluck(:franchise_id, :name).group_by(&:first).transform_values { |rows| rows.map(&:last) }
        FranchiseAlias.pluck(:name_key, :franchise_id).to_h { |key, id| [ key, characters.fetch(id, []) ] }
      end
    end

    # A product reads one listing; of its joins the one that listing came by counts.
    def followed
      @followed ||= SuccessorCandidate.where(status: "joined").joins(:product, prepared_product: [ :shop_product, :primary_source ])
                                      .where(prepared_products: { hold: "stock_only" }, products: { supplier_id: @catalogue.supplier&.id }).where("prepared_product_sources.product_id = successor_candidates.product_id")
                                      .pluck("shop_products.shopify_product_id", "products.external_id", :decided_at).to_h { |id, listing, at| [ id, Followed.new(external_id: listing, at: at) ] }
    end

    def linked
      @linked ||= PreparedProductSource.joins(:product).joins(prepared_product: :shop_product).where(products: { supplier_id: @catalogue.supplier&.id })
                                       .where.not(products: { external_id: nil }).pluck("products.external_id", "shop_products.shopify_product_id").to_h
    end
  end
end
