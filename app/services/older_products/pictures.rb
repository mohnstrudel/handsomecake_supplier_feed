module OlderProducts
  # What the pictures say about a product of the shop and a card of the
  # supplier's catalogue (#165; docs/SHOPIFY.md, "The pictures of the
  # comparison"): whether the card shows one of the product's pictures. It
  # reads the stored fingerprints (shop_pictures, card_pictures) alone and
  # stores nothing; it gives no product a class.
  #
  # "The same picture" is Images::Fingerprint#alike? as it is: the same photo
  # saved again. It says which figure a listing shows, never which version
  # or size. "Another picture" says nothing about the statue: many a listing
  # has new photographs of the same one.
  class Pictures
    # kind:
    #   same        the card's picture is one of the product's (picture: which)
    #   earlier     a picture the card showed before is; the one now is not
    #   other       both sides were read, and none is the same
    #   not_read    the card's picture, or one of the product's, was not read yet,
    #               or one of the product's was not answered (ShopPicture.read?)
    #   unreadable  a picture of either side could not be read, or says too
    #               little to be compared, and none of the others is the same
    #   none        the card has no picture
    #   no_own      the product had no picture in the shop when their addresses
    #               were read last. One that was not among the products read
    #               then is not_read: the data does not say what it has.
    Mark = Data.define(:kind, :picture) do
      def initialize(kind:, picture: nil) = super
      def found? = %i[same earlier].include?(kind)
    end

    # A picture of a product: its place, from 1, its address (nil where that
    # is not at the shop's picture server), its fingerprint or nil.
    Own = Data.define(:position, :url, :read, :print)

    # cards: { a product's ID in the shop => the cards beside it }.
    def initialize(cards)
      @cards = cards
    end

    # The product's pictures in the shop's order (Own).
    def of(product_id) = own.fetch(product_id, [])

    # Whether the shop had no picture of the product when it was asked last.
    def without?(product_id) = of(product_id).empty? && without.include?(product_id)

    def mark(product_id, card) = (@marks ||= {})[[ product_id, card.external_id ]] ||= compare(product_id, card)

    # What the content review said of the picture at an address it did not approve (HeldBackPicture), or nil: such a one is not shown.
    def held_back(url) = (@held_back ||= HeldBackPicture.statuses)[url]

    # Whether one of the cards beside the product shows, or showed, a picture of it.
    def found?(product_id) = @cards.fetch(product_id, []).any? { |card| mark(product_id, card).found? }

    private

    def compare(product_id, card)
      pictures = of(product_id)
      return Mark.new(kind: :none) if card.thumbnail_url.blank?
      return Mark.new(kind: :no_own) if without?(product_id)

      shown = theirs.fetch(card.external_id, [])
      now, before = shown.partition { |url, _| url == card.thumbnail_url }
      { same: now, earlier: before }.each do |kind, prints|
        match = pictures.find { |picture| prints.any? { |_, print| print && picture.print&.alike?(print) } }
        return Mark.new(kind: kind, picture: match) if match
      end

      return Mark.new(kind: :not_read) if now.empty? || pictures.empty? || pictures.any? { |picture| !picture.read }
      return Mark.new(kind: :unreadable) unless [ now.first.last, *pictures.map(&:print) ].all? { |print| print&.current? && print.informative? }

      Mark.new(kind: :other)
    end

    def without = @without ||= ShopPictureReading.last_addressed&.without_pictures.to_a.to_set

    def own
      @own ||= ShopPicture.where(shopify_product_id: @cards.keys).order(:shopify_product_id, :position).pluck(:shopify_product_id, :position, :url, :fingerprint, :failure)
                          .group_by(&:first).transform_values { |rows| rows.map { |_, position, url, print, failure| Own.new(position: position, url: (url if Images::SmallFile.at_the_shop?(url)), read: ShopPicture.read?(print, failure), print: Images::Fingerprint.parse(print)) } }
    end

    # { a listing's ID => [ [ address, fingerprint or nil ] ] }, of every picture a card showed.
    def theirs
      @theirs ||= CardPicture.where(supplier_id: Supplier.active.select(:id), external_id: @cards.values.flatten.map(&:external_id).uniq)
                             .pluck(:external_id, :url, :fingerprint).group_by(&:first).transform_values { |rows| rows.map { |_, url, print| [ url, Images::Fingerprint.parse(print) ] } }
    end
  end
end
