module OlderProducts
  # The supplier's catalogue as the comparison with the shop's older
  # products reads it (#51; docs/SHOPIFY.md, "The older products and the
  # supplier's catalogue"): the cards the walks kept (catalog_cards), the
  # listings the hourly synchronisation met there (products), and whether
  # there is a basis to say anything from them. It reads the database alone
  # and writes nothing.
  #
  # The basis is CatalogWalk.absence_walks: two complete walks of the last
  # 30 days that began at the same address, were told how many listings
  # there are and kept every card. Without it nothing is compared: one walk,
  # or an unfinished one, does not say what the catalogue lacks.
  #
  # A card counts as shown by the catalogue where one of the two walks, or
  # anything since the older of them began, saw it. A card seen before that
  # only is gone: it is no candidate, and it still tells how the supplier
  # spells a studio (#known?).
  #
  # The synchronisation reads the catalogue's first pages every hour, so it
  # knows a listing published, or put back, since the last walk: such a
  # listing stands beside the cards, and one that has a card counts as last
  # seen when either saw it. The walks alone would call a product gone whose
  # listing came back yesterday. And it reads the pages of the listings it
  # knows: one whose page could be read since the older walk began, while
  # neither walk nor the synchronisation met it on the catalogue, may still
  # be sold there. It stands beside the cards as one that is in doubt
  # (#doubtful?), so that its product is not called gone.
  class Catalogue
    # delisted_at: when the supplier's page of the listing was found gone,
    # and page_read_at when it was last read, where the application reads
    # that page. first_seen_at: when a walk first kept the card, or the
    # synchronisation first met the listing, whichever was earlier.
    Card = Data.define(:external_id, :title, :url, :thumbnail_url, :kind, :button, :last_seen_at, :reading, :delisted_at, :page_read_at, :first_seen_at) do
      # The card of a pre-order that closed says so as well (CatalogCard).
      def sold_out? = button == "out_of_stock"
      # Its page was found gone, and nothing saw it since.
      def gone? = delisted_at.present? && delisted_at > last_seen_at
    end

    # A studio as the titles of its cards write it (Fit.studio_name): its key,
    # the name written most often, how many cards the catalogue shows of it, and
    # when a card of it was first seen.
    Studio = Data.define(:key, :name, :cards, :first_seen_at)

    COLUMNS = %i[external_id title url thumbnail_url kind button last_seen_at created_at].freeze
    LISTING = %i[external_id original_title source_url thumbnail_url last_seen_at delisted_at last_scraped_at first_seen_at].freeze

    attr_reader :supplier, :walks

    # The catalogue the shop's products are compared with: that of the one
    # active supplier. With none, or with several, nothing is compared.
    def self.of_shop(now: Time.current)
      suppliers = Supplier.active.order(:id).limit(2).to_a
      new(suppliers.one? ? suppliers.first : nil, now: now)
    end

    def initialize(supplier, now: Time.current)
      @supplier = supplier
      @now = now
      @walks = supplier && CatalogWalk.absence_walks(supplier, now: now)
    end

    def basis? = @walks.present?
    def newer = @walks&.first
    def older = @walks&.last
    # Cards seen from here on are what the catalogue shows.
    def since = older&.started_at
    # From here on the older walk no longer counts, and with it the basis.
    def holds_until = older && older.completed_at + CatalogWalk::CURRENT_FOR

    # The complete walks of the last 30 days, the latest first, whether they bear a basis or not (CatalogWalk#bears_absence?).
    def complete_walks = @supplier ? CatalogWalk.current(@now).where(supplier_id: @supplier.id).order(completed_at: :desc, id: :desc).to_a : []
    def unfinished = @supplier && CatalogWalk.unfinished_for(@supplier)

    # The cards the catalogue shows that begin with one of these studios' keys.
    def cards(keys)
      return [] unless basis?

      (@cards ||= {})[keys] ||= keys.flat_map { |key| shown.fetch(key, []) }.uniq(&:external_id)
    end

    # The cards the catalogue shows that have one of these words, or two
    # neighbours that make one (Fit.spellings), whatever their studio.
    def spelled(words) = basis? ? words.flat_map { |word| by_word.fetch(word, []) }.uniq(&:external_id) : []

    # The cards the catalogue shows whose studio cannot be read: the title
    # begins with another script than the Latin one, or has none of its
    # letters, and none of these studios' keys is in the studio's place.
    def unreadable(keys) = basis? ? current.select { |card| card.reading.unreadable && !card.reading.prefixes.intersect?(keys) } : []

    # Whether it is in doubt that the catalogue still shows a card: the later
    # walk did not see it, nor anything since, or its page was found gone.
    def doubtful?(card) = card.last_seen_at < newer.started_at || card.gone?

    # Whether only its page says that a listing is still there: neither walk nor anything since met it on the catalogue.
    def page_only?(card) = card.last_seen_at < since

    # The card of this ID, where the catalogue shows it.
    def card(external_id) = basis? ? by_id[external_id.to_s] : nil

    # Whether a walk ever kept a card that begins with this studio's key.
    def known?(key) = ever.include?(key)

    # The cards and listings first seen after a time, the earliest first.
    def met_since(time) = by_first_seen.bsearch_index { |card| card.first_seen_at > time }.then { |from| from ? by_first_seen[from..] : [] }

    # The key of the studio a card's title names (Fit.studio_name), "" where it does not say where the name ends.
    def studio_key(card) = (@studio_keys ||= {}.compare_by_identity)[card] ||= Imports::Names.studio_key(Fit.studio_name(card.title))

    # A card the catalogue shows that has this studio's name anywhere in its title, or nil.
    def naming(key) = ((@naming ||= {})[key] ||= [ (current.find { |card| Fit.names_studio?(card.reading, [ key ]) } if basis? && key.present?) ]).first

    # { a studio's key => Studio }, of every card a walk ever kept and every
    # listing the synchronisation met: what a person chooses from, by name.
    def studios
      @studios ||= begin
        shown = basis? ? current.to_set(&:external_id) : Set.new
        (all + gone).group_by { |card| studio_key(card) }.select { |key, _| key.present? && known?(key) }.to_h do |key, cards|
          names = cards.map { |card| Fit.studio_name(card.title) }.tally
          name = names.min_by { |written, count| [ -count, written ] }.first
          [ key, Studio.new(key: key, name: name, cards: cards.count { |card| shown.include?(card.external_id) }, first_seen_at: cards.filter_map(&:first_seen_at).min) ]
        end.sort_by { |_, studio| [ studio.name.downcase, studio.name ] }.to_h
      end
    end

    private

    # The cards the catalogue shows, and those whose page alone could be
    # read since. A listing without a card whose page is gone is none of them.
    def current = @current ||= all.select { |card| card.last_seen_at >= since || (card.page_read_at && card.page_read_at >= since && !card.gone?) }

    def shown = @shown ||= index { |card| card.reading.prefixes }
    def by_word = @by_word ||= index { |card| card.reading.spellings }

    def index
      current.each_with_object({}) { |card, index| yield(card).each { |key| (index[key] ||= []) << card } }
    end

    def by_id = @by_id ||= current.index_by(&:external_id)

    def ever = @ever ||= (all + gone).flat_map { |card| card.reading.prefixes }.to_set

    def by_first_seen = @by_first_seen ||= (all + gone).select(&:first_seen_at).sort_by { |card| [ card.first_seen_at, card.external_id ] }

    def all = read.first
    # The listings without a card whose page was found gone.
    def gone = read.last

    # [ the cards and the listings that have none, the listings without a card that are gone ]
    def read
      @read ||= begin
        listings = rows(Product, LISTING).index_by(&:first)
        cards = rows(CatalogCard, COLUMNS).map do |*card, last_seen, kept|
          *, seen, delisted, page, met = listings[card.first]
          Card.new(*card, [ last_seen, seen ].compact.max, Fit.read(card[1]), delisted, page, [ kept, met ].compact.min)
        end
        others = listings.except(*cards.map(&:external_id)).values.map { |id, title, url, picture, seen, delisted, page, met| Card.new(id, title, url, picture, nil, nil, seen, Fit.read(title), delisted, page, met) }
        lost, there = others.partition(&:gone?)
        [ cards + there, lost ]
      end
    end

    def rows(model, columns) = @supplier ? model.where(supplier_id: @supplier.id).where.not(external_id: nil).order(:id).pluck(*columns) : []
  end
end
