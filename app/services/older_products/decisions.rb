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
  # a walk saw another card, or somebody else decided meanwhile.
  class Decisions
    # One save at a time (pg_advisory_xact_lock).
    LOCK = [ 48_219, 1 ].freeze
    CARD = /\Acard:(\d{1,18})\z/

    # saved: the rows written. changed: the products whose row was another
    # than the page showed. refused: the choices the product's class does
    # not offer.
    Result = Data.define(:saved, :changed, :refused) do
      def any? = saved.any?
    end

    def initialize(by:)
      raise ArgumentError, "Say who decides." if by.blank?

      @by = by.to_s
    end

    # words: { vendor => true or false }, of vendors the page may decide
    # about (known). Writes a row where the word differs from the one that
    # holds, and returns those rows.
    def save_vendors(words, known:)
      locked do
        standing = VendorDecision.standing
        words.slice(*known).filter_map do |vendor, word|
          next unless [ true, false ].include?(word)
          next if (standing[vendor]&.not_suppliers || false) == word

          VendorDecision.create!(vendor: vendor, not_suppliers: word, decided_by: @by)
        end
      end
    end

    # choices: { the shop's ID of a product => "card:<the card's ID>",
    # "none", "left_out" or "take_back" }. seen: { ID => the signature the
    # page showed }. The block gives the classes as they are now
    # (OlderProducts::Classes), read under the lock.
    def save_products(choices, seen:)
      locked do
        classes = yield
        saved, changed, refused = [], [], []
        choices.each do |id, choice|
          verdict = classes[id]
          next changed << id unless verdict && verdict.signature == seen[id]

          row = row_for(verdict, choice.to_s, classes)
          row ? saved << OlderProductDecision.create!(row) : refused << id
        end
        Result.new(saved: saved, changed: changed, refused: refused)
      end
    end

    private

    def locked
      ApplicationRecord.transaction do
        ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK.join(', ')})")
        yield
      end
    end

    # The row a choice makes of a product as it stands, or nil where its
    # class does not offer that choice.
    def row_for(verdict, choice, classes)
      shown = {
        shopify_product_id: verdict.product.id, product_title: verdict.product.title, vendor: verdict.product.vendor,
        candidates: verdict.candidates.map(&:external_id), decided_by: @by
      }
      if (id = choice[CARD, 1])
        card = verdict.candidates.find { |candidate| candidate.external_id == id }
        return nil unless verdict.klass == "not_clear" && card && !classes.taken?(card, verdict.product)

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
