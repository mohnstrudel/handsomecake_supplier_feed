module OlderProducts
  # The supplier's catalogue as the comparison with the shop's older
  # products reads it (#51; docs/SHOPIFY.md, "The older products and the
  # supplier's catalogue"): the cards the walks kept (catalog_cards), and
  # whether there is a basis to say anything from them. It reads the
  # database alone and writes nothing.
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
  class Catalogue
    Card = Data.define(:external_id, :title, :url, :thumbnail_url, :kind, :button, :last_seen_at, :reading)

    COLUMNS = %i[external_id title url thumbnail_url kind button last_seen_at].freeze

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

    # The complete walks of the last 30 days, the latest first, whether they bear a basis or not.
    def complete_walks = @supplier ? CatalogWalk.current(@now).where(supplier_id: @supplier.id).order(completed_at: :desc, id: :desc).to_a : []
    def unfinished = @supplier && CatalogWalk.unfinished_for(@supplier)

    # The cards the catalogue shows that begin with one of these studios' keys.
    def cards(keys) = basis? ? keys.flat_map { |key| shown.fetch(key, []) }.uniq : []

    # The card of this ID, where the catalogue shows it.
    def card(external_id) = basis? ? by_id[external_id.to_s] : nil

    # Whether a walk ever kept a card that begins with this studio's key.
    def known?(key) = ever.include?(key)

    private

    def shown
      @shown ||= all.each_with_object({}) do |card, index|
        next unless card.last_seen_at >= since

        card.reading.prefixes.each { |prefix| (index[prefix] ||= []) << card }
      end
    end

    def by_id = @by_id ||= all.select { |card| card.last_seen_at >= since }.index_by(&:external_id)
    def ever = @ever ||= all.flat_map { |card| card.reading.prefixes }.to_set

    def all
      @all ||= @supplier ? CatalogCard.where(supplier_id: @supplier.id).order(:id).pluck(*COLUMNS).map { |row| Card.new(*row, Fit.read(row[1])) } : []
    end
  end
end
