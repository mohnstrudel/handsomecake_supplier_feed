require "digest"

module OlderProducts
  # A vendor of the shop's older products, as the vendors' page shows it and
  # as a save finds it again (#51, #162; docs/SHOPIFY.md, "The older products
  # and the supplier's catalogue"): its products with their classes and the
  # units customers can buy, what the catalogue shows under its name, the word
  # that stands, and what a person can say. It reads what it is given and
  # writes nothing.
  class Vendor
    # units: how many of the product customers can buy (what is available of its variants).
    Row = Data.define(:id, :title, :units, :verdict) do
      def unclear? = verdict.klass == "not_clear"
    end

    attr_reader :name, :rows

    # verdicts: those of the vendor's products. units: { a product's ID => units }.
    def initialize(name, verdicts:, units:, classes:, decision: nil)
      @name = name
      @classes = classes
      @latest = decision
      @rows = verdicts.map { |verdict| Row.new(id: verdict.product.id, title: verdict.product.title, units: units.fetch(verdict.product.id, 0), verdict: verdict) }
                      .sort_by { |row| [ -row.units, row.title.downcase, row.id ] }
    end

    # The latest row about the vendor, also one that took a word back.
    def decision = @latest
    # The word that stands, or nil.
    def word = (@latest.word unless @latest.nil? || @latest.taken_back?)
    def known_as = (@latest.known_as if word == "known_as")

    def unclear = @unclear ||= rows.select(&:unclear?)
    # Units on offer of the products that are not clear.
    def units = unclear.sum(&:units)

    # The products "the supplier lists nothing of this studio" would make "no
    # longer listed" if a person said it now: those whose studio the catalogue
    # never showed under any spelling the code reads. None while the vendor is
    # said to be another studio, and none that has a listing beside it of a
    # studio the vendor was once said to be: that one is a decision of its own.
    def unlisted = @unlisted ||= word == "known_as" ? [] : unclear.select { |row| row.verdict.reason == "studio_unknown" && row.verdict.candidates.empty? }
    # The listing that may be of this studio all the same, for a product of
    # these: a person looks at it before the word is said (Classes#listing_like). Or nil.
    def listing(row) = (@listings ||= {})[row.id] ||= @classes.listing_like(row.verdict.product)
    # Those that word makes "no longer listed" now.
    def said_unlisted = @said_unlisted ||= rows.select { |row| row.verdict.reason == "nothing_listed" }

    # How many cards the catalogue shows under the vendor's name, nil without a basis.
    def cards = (catalogue.cards(keys).size if catalogue.basis?)
    # Whether a walk ever kept a card under the vendor's name.
    def known? = keys.any? { |key| catalogue.known?(key) }
    # Whether the catalogue has the whole name, not only a part of a collaboration.
    def on_catalogue? = catalogue.known?(key)

    # The studios of the catalogue written like this one, for a vendor whose
    # name it does not have: offered, never chosen by code.
    def offers = @offers ||= on_catalogue? || unclear.empty? ? [] : @classes.studios_like(unclear.map { |row| row.verdict.product })

    # The studio a person named, by its key; nil where the catalogue does not know it, or it is the vendor's own name.
    def studio(text) = catalogue.studios[Imports::Names.studio_key(text)]&.then { |studio| studio if name.present? && rows.any? && studio.key != key }

    # What the page showed of the vendor: a save that finds another signature leaves it alone.
    def signature
      shown = rows.map { |row| [ row.id, row.title, row.units, row.verdict.klass, row.verdict.reason ].join(" ") }.sort
      listings = unlisted.filter_map { |row| listing(row)&.then { |card| [ row.id, card.external_id, card.title ].join(" ") } }.sort
      Digest::SHA256.hexdigest([ name, @latest&.id, *offers.map(&:key), *shown, *listings ].join("\n"))[0, 24]
    end

    private

    def catalogue = @classes.catalogue
    def key = Imports::Names.studio_key(name)
    def keys = @keys ||= Fit.keys([ name ])
  end
end
