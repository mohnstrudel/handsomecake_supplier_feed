module OlderProducts
  # The one writer of a person's words about the shop's older products
  # (#51; docs/SHOPIFY.md, "The older products and the supplier's
  # catalogue"): vendor_decisions and older_product_decisions. It adds rows
  # and changes none, and it writes nothing else: no link, no stock, no
  # hold, no push, no job, no request.
  #
  # A word is taken only for what the page showed. Each row of the page
  # carries a signature of the product as it was shown (its title, its
  # vendor, its class with the reason, the cards beside it, its latest
  # word). The save works the classes out again, under a lock, and leaves a
  # row alone whose signature is another by then: the shop was read again,
  # a walk saw another card, or somebody else decided meanwhile. The vendors'
  # page does the same with what it showed of a vendor (Vendor#signature).
  class Decisions
    # One save at a time (pg_advisory_xact_lock).
    LOCK = [ 48_219, 1 ].freeze
    CARD = /\Acard:(\d{1,18})\z/
    STUDIO = /\Astudio:(.{1,200})\z/

    # saved: the rows written. changed: the products whose row was another
    # than the page showed. refused: the choices the product's class does
    # not offer. twice: { product => its title } of those one card was
    # chosen for together with another product of the same save: a card
    # belongs to one product, and which one is not said, so none is written.
    Result = Data.define(:saved, :changed, :refused, :twice) do
      def any? = saved.any?
    end

    # The same of a save of the vendors, by their names.
    VendorResult = Data.define(:saved, :changed, :refused)

    # One save about older products at a time, until the transaction ends: this class's and TakeInRequests'.
    def self.lock! = ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK.join(', ')})")

    def initialize(by:)
      raise ArgumentError, "Say who decides." if by.blank?

      @by = by.to_s
    end

    # words: { vendor => "not_suppliers", "nothing_listed", "taken_back" or
    # "studio:<a studio of the catalogue>" }. seen: { vendor => the signature
    # the page showed }. The block gives { vendor => OlderProducts::Vendor } as
    # they are now, read under the lock.
    def save_vendors(words, seen:)
      locked do
        vendors = yield
        saved, changed, refused = [], [], []
        words.each do |name, word|
          vendor = vendors[name]
          next changed << name unless vendor && vendor.signature == seen[name]

          row = vendor_row(vendor, word.to_s)
          row ? saved << VendorDecision.create!(vendor: name, decided_by: @by, **row) : refused << name
        end
        VendorResult.new(saved: saved, changed: changed, refused: refused)
      end
    end

    # choices: { the shop's ID of a product => "card:<the card's ID>",
    # "none", "left_out" or "take_back" }. seen: { ID => the signature the
    # page showed }. The block gives the classes as they are now
    # (OlderProducts::Classes), read under the lock.
    def save_products(choices, seen:)
      locked do
        classes = yield
        rows, changed, refused = {}, [], []
        choices.each do |id, choice|
          verdict = classes[id]
          next changed << id unless verdict && verdict.signature == seen[id]

          row = row_for(verdict, choice.to_s, classes)
          row ? rows[id] = row : refused << id
        end
        named = rows.values.filter_map { |row| row[:card_external_id] }.tally
        twice, once = rows.partition { |_, row| named.fetch(row[:card_external_id], 0) > 1 }.map(&:to_h)
        Result.new(saved: once.values.map { |row| OlderProductDecision.create!(row) }, changed: changed, refused: refused, twice: twice.transform_values { |row| row[:product_title] })
      end
    end

    private

    def locked
      ApplicationRecord.transaction do
        self.class.lock!
        yield
      end
    end

    # What a word writes of a vendor as it stands, or nil where the word cannot be said of it.
    def vendor_row(vendor, word)
      if (text = word[STUDIO, 1])
        studio = vendor.studio(text)
        { word: "known_as", known_as: studio.name } if studio && studio.name != vendor.known_as
      elsif word == "nothing_listed"
        # The products it holds for: those it is said of now, and those it was said of before and still holds for.
        products = (vendor.unlisted + vendor.said_unlisted).map { |row| { "id" => row.id, "title" => row.title } }
        { word: word, products: products } if vendor.unlisted.any?
      elsif word == "not_suppliers" then { word: word } unless vendor.word == word
      elsif word == "taken_back" then { word: word } if vendor.word
      end
    end

    # The row a choice makes of a product as it stands, or nil where its
    # class does not offer that choice.
    def row_for(verdict, choice, classes)
      shown = {
        shopify_product_id: verdict.product.id, product_title: verdict.product.title, vendor: verdict.product.vendor,
        candidates: verdict.shown, decided_by: @by
      }
      if (id = choice[CARD, 1])
        card = verdict.candidates.find { |candidate| candidate.external_id == id }
        return nil unless verdict.klass == "not_clear" && card && verdict.owner(card).nil?

        shown.merge(kind: "card", supplier_id: classes.catalogue.supplier.id, card_external_id: card.external_id, card_title: card.title)
      elsif choice == "none"
        shown.merge(kind: "none") if verdict.klass == "not_clear" && classes.catalogue.basis?
      elsif choice == "left_out"
        shown.merge(kind: "left_out") if %w[still_listed no_longer_listed not_clear].include?(verdict.klass)
      elsif choice == "take_back"
        shown.merge(kind: "taken_back") if verdict.decision
      end
    end
  end
end
