module OlderProducts
  # Which listings the supplier's catalogue shows have, or had, a picture of
  # which product of the shop (#165; docs/SHOPIFY.md, "The class by the
  # picture"), over all of them at once: what the comparison
  # (OlderProducts::Classes) asks. It reads the stored fingerprints
  # (shop_pictures, card_pictures) alone, stores nothing and gives no
  # product a class.
  #
  # "The same picture" is Images::Fingerprint#alike? as it is. Fingerprints
  # that are alike agree in one of five pieces of their 64 bits at least
  # (Imports::Successors::Evidence::PIECES), so that only those are compared.
  #
  # A picture that very many show says nothing about any figure (a banner, a
  # placeholder, a size chart): one that more than CARDS listings show, or
  # more than PRODUCTS products of the shop (#telling?). It gives no product
  # a card and takes none away; but a product is not called "no longer
  # listed" past it either (#cards has it, #telling not).
  class SamePictures
    CARDS = 4
    PRODUCTS = 2
    # Where the five pieces of the 64 bits lie, as [ how far to shift, a mask ].
    PIECES = Imports::Successors::Evidence::PIECES.map { |offset, length| [ 64 - (4 * (offset + length)), (1 << (4 * length)) - 1 ] }.freeze

    INTERRUPTED = "Interrupted".freeze
    CURRENT = "#{Images::Fingerprint::VERSION}:".freeze

    # A fingerprint as it is stored, its 64 bits, and whose it is (a listing's or a product's ID).
    Print = Data.define(:of, :bits, :text) do
      def alike?(other) = Images::Fingerprint.parse(text)&.alike?(Images::Fingerprint.parse(other.text)) == true
    end

    # shown: whether the catalogue shows a listing, by its ID. What it shows no longer has no picture here.
    def initialize(supplier, shown:)
      @supplier = supplier
      @shown = shown
    end

    # The listings that show, or showed before, one of the product's pictures: { their ID => whether that picture says something }.
    def cards(product_id) = found.fetch(product_id, NONE)
    # Those of a picture that says something.
    def telling(product_id) = cards(product_id).select { |_, telling| telling }.keys

    # The other products of the shop that have a picture of this listing.
    def products(card_id, but:) = (by_card.fetch(card_id, []) - [ but ])

    # The other listings that show a picture of this one.
    def like(card_id) = (prints_of.fetch(card_id, []).flat_map { |print| alike(print).map(&:of) }.uniq - [ card_id ])

    # Whether every picture the product has in the shop was asked for, and it has one: a picture not read yet may be another listing's.
    def product_read?(product_id) = asked[product_id] == true

    # Whether the picture the card shows now was asked for, or it has none.
    def card_read?(card) = card.thumbnail_url.blank? || card.thumbnail_url.size > CardPicture::LONGEST || done.include?([ card.external_id, card.thumbnail_url ])

    private

    NONE = {}.freeze
    private_constant :NONE

    # { a product's ID => { a listing's ID => whether that picture says something } }
    def found
      @found ||= pairs.group_by { |product, _| product }.transform_values do |rows|
        rows.group_by { |_, theirs| theirs.of }.transform_values { |same| same.any? { |_, theirs| telling?(theirs) } }
      end
    end

    # [ [ a product's ID, a listing's print that is alike to one of its pictures ] ]
    def pairs = @pairs ||= own.flat_map { |print| alike(print).map { |theirs| [ print.of, theirs ] } }

    def by_card = @by_card ||= pairs.group_by { |_, theirs| theirs.of }.transform_values { |rows| rows.map(&:first).uniq }

    def telling?(theirs)
      @products_of ||= pairs.each_with_object({}.compare_by_identity) { |(product, print), sums| (sums[print] ||= Set.new) << product }
      (@telling ||= {}.compare_by_identity).fetch(theirs) { @telling[theirs] = @products_of.fetch(theirs).size <= PRODUCTS && alike(theirs).map(&:of).uniq.size <= CARDS }
    end

    # The listings' prints that are alike to this one, itself included where it is one.
    def alike(print)
      near = []
      PIECES.each_with_index do |(shift, mask), piece|
        # The bits first: nearly all of these differ there, and there are many.
        index[((print.bits >> shift) & mask) << 3 | piece]&.each { |other| near << other if (print.bits ^ other.bits).to_s(2).count("1") <= Images::Fingerprint::MAX_DISTANCE }
      end
      near.uniq(&:object_id).select { |other| print.alike?(other) }
    end

    # { a piece and its place => the listings' prints that have it }
    def index
      @index ||= prints_of.values.flatten.each_with_object({}) do |print, index|
        PIECES.each_with_index { |(shift, mask), piece| (index[((print.bits >> shift) & mask) << 3 | piece] ||= []) << print }
      end
    end

    # { a listing's ID => its prints }: of every picture it shows or showed.
    def prints_of = @prints_of ||= theirs.filter_map { |id, _, print, *| print_of(id, print) if print && @shown.call(id) }.group_by(&:of)

    # Every picture a listing showed that was asked for and will not be again soon.
    def done
      @done ||= theirs.filter_map { |id, url, print, failure, attempts| [ id, url ] if CardPicture.settled?(print, failure, attempts) }.to_set
    end

    def theirs = @theirs ||= @supplier ? CardPicture.where(supplier_id: @supplier.id).pluck(:external_id, :url, :fingerprint, :failure, :attempts) : []

    def own = @own ||= ours.filter_map { |id, print, _| print_of(id, print) if print }
    # { a product's ID => whether each of its pictures was read, or could not be }. One whose reading is under way, or broke off, was neither.
    def asked = @asked ||= ours.group_by(&:first).transform_values { |rows| rows.all? { |_, print, failure| failure ? failure != INTERRUPTED : print.to_s.start_with?(CURRENT) } }
    def ours = @ours ||= ShopPicture.pluck(:shopify_product_id, :fingerprint, :failure)

    # nil for one of an earlier version. One that says too little is alike to nothing (Images::Fingerprint#alike?).
    def print_of(whose, text) = (Print.new(of: whose, bits: text[CURRENT.size, 16].to_i(16), text: text) if text.start_with?(CURRENT))
  end
end
