module OlderProducts
  # Which listings the supplier's catalogue shows have, or had, a picture of
  # which product of the shop (#165; docs/SHOPIFY.md, "The class by the
  # picture"), over all of them at once: what the comparison
  # (OlderProducts::Classes) asks. It reads the stored fingerprints
  # (shop_pictures, card_pictures) alone, stores nothing and gives no
  # product a class.
  #
  # "The same picture" is Images::Fingerprint#alike? as it is. The database
  # looks for the pairs worth comparing (ALIKE): fingerprints that are alike
  # agree in one of five pieces of their 64 bits at least
  # (Imports::Successors::Evidence::PIECES) and differ in few of them. So
  # Ruby holds the few fingerprints that were found, never all of them. Each
  # fingerprint is held once, with whose it is, and no list has every
  # product beside every listing: a placeholder may stand on hundreds of both.
  #
  # A picture that very many show says nothing about any figure (a banner, a
  # placeholder, a size chart): one that more than CARDS listings show, or
  # more than PRODUCTS products of the shop (#telling?). Of the shop's, every
  # product counts whose pictures were read: also one taken in for its stock
  # that is compared no more since its stock was taken over (#170). It shows
  # the figure all the same, so what is said of the others stays as it was
  # before the take-over. A picture that says nothing gives no product a card
  # and takes none away; but a product is not called "no longer listed" past
  # it either (#cards has it, #telling not).
  class SamePictures
    CARDS = 4
    PRODUCTS = 2

    # The fingerprints of today's version, as text.
    CURRENT = "fingerprint LIKE '#{Images::Fingerprint::VERSION}:%'".freeze
    START = Images::Fingerprint::VERSION.size + 2
    PIECE = Imports::Successors::Evidence::PIECES.map.with_index { |(offset, length), index| "'#{index}' || substring(fingerprint FROM #{START + offset} FOR #{length})" }.join(", ").freeze
    BITS = "('x' || substring(%s.fingerprint FROM #{START} FOR 16))::bit(64)".freeze
    # [ one fingerprint, another that may be alike to it ], of these two selections of fingerprints.
    ALIKE = <<~SQL.squish.freeze
      SELECT DISTINCT one.fingerprint, other.fingerprint
      FROM (SELECT fingerprint, unnest(ARRAY[#{PIECE}]) AS piece FROM (%<one>s) ones) one
      JOIN (SELECT fingerprint, unnest(ARRAY[#{PIECE}]) AS piece FROM (%<other>s) others) other ON other.piece = one.piece
      WHERE length(replace((#{format(BITS, 'one')} # #{format(BITS, 'other')})::text, '0', '')) <= #{Images::Fingerprint::MAX_DISTANCE}
    SQL

    # shown: whether the catalogue shows a listing, by its ID. What it shows no longer has no picture here.
    def initialize(supplier, shown:)
      @supplier = supplier
      @shown = shown
    end

    # The listings that show, or showed before, one of the product's pictures: { their ID => whether that picture says something }.
    def cards(product_id)
      own.fetch(product_id, NONE).flat_map { |print| found.fetch(print, NONE) }.uniq.each_with_object({}) do |theirs, cards|
        listings.fetch(theirs, NONE).each { |id| cards[id] ||= telling?(theirs) }
      end
    end

    # Those of a picture that says something.
    def telling(product_id) = cards(product_id).select { |_, telling| telling }.keys

    # The other products of the shop that have a picture of this listing.
    def products(card_id, but:) = prints_of.fetch(card_id, NONE).flat_map { |print| products_of(print) }.uniq - [ but ]

    # The other listings that show a picture of this one, which shows one of a product.
    def like(card_id) = prints_of.fetch(card_id, NONE).flat_map { |print| listings_like(print) }.uniq - [ card_id ]

    # Whether every picture the product has in the shop was read, or cannot be
    # (ShopPicture.read?), and it has one: a picture not read yet, or not
    # answered, may be another listing's.
    def product_read?(product_id) = asked[product_id] == true
    # Whether a picture the product has in the shop was not.
    def product_unread?(product_id) = asked[product_id] == false

    # Whether the product has pictures in the shop and each of them can be compared: read, and with enough in it.
    def comparable?(product_id) = asked.key?(product_id) && !incomparable.include?(product_id)

    # Whether the picture a listing shows now, not one it showed before, is one of the product's and says something.
    def shows_now?(card, product_id)
      print = shown_now[[ card.external_id, card.thumbnail_url ]]
      print.present? && found_by.fetch(print, NONE).intersect?(own.fetch(product_id, NONE)) && telling?(print)
    end

    # Whether the picture the card shows now was asked for, or it has none.
    def card_read?(card) = card.thumbnail_url.blank? || card.thumbnail_url.size > CardPicture::LONGEST || done.include?([ card.external_id, card.thumbnail_url ])

    private

    NONE = [].freeze
    private_constant :NONE

    def telling?(print) = (@telling ||= {}).fetch(print) { @telling[print] = products_of(print).size <= PRODUCTS && listings_like(print).size <= CARDS }

    # The products that have a picture alike to this one of a listing, and the listings that have one.
    def products_of(print) = found_by.fetch(print, NONE).flat_map { |own| products_with.fetch(own, NONE) }.uniq
    def listings_like(print) = like_theirs.fetch(print, NONE).flat_map { |other| listings.fetch(other, NONE) }.uniq

    # { a print of the shop => the listings' prints that are alike to it }, and the other way round.
    def found = @found ||= alike(ours.where(CURRENT), theirs.where(CURRENT))
    def found_by = @found_by ||= found.each_with_object({}) { |(own, prints), by| prints.each { |print| (by[print] ||= []) << own } }

    # { a print of a listing that shows a picture of the shop => the listings' prints that are alike to it, itself included }
    def like_theirs = @like_theirs ||= prints_of.empty? ? {} : alike(theirs.where(CURRENT).where(external_id: prints_of.keys), theirs.where(CURRENT))

    # { a product's ID => its prints that were found }, and the other way round.
    def own = @own ||= by_first(ours_found)
    def products_with = @products_with ||= by_first(ours_found.map(&:reverse))
    def ours_found = @ours_found ||= ours.where(fingerprint: found.keys).distinct.pluck(:shopify_product_id, :fingerprint)

    # { a listing's ID => all its prints }, of the listings that show a picture of the shop.
    def prints_of
      @prints_of ||= begin
        ids = theirs.where(fingerprint: found_by.keys).distinct.pluck(:external_id).select { |id| @shown.call(id) }
        by_first(theirs.where(CURRENT).where(external_id: ids).distinct.pluck(:external_id, :fingerprint))
      end
    end

    # { a print => the listings the catalogue shows that have it }, of every print one of the two searches found.
    def listings
      @listings ||= by_first(theirs.where(fingerprint: (found_by.keys + like_theirs.values.flatten).uniq).distinct.pluck(:fingerprint, :external_id).select { |_, id| @shown.call(id) })
    end

    # { a print of the first selection => those of the second that are alike to it }
    def alike(ones, others)
      sql = format(ALIKE, one: ones.distinct.select(:fingerprint).to_sql, other: others.distinct.select(:fingerprint).to_sql)
      ApplicationRecord.connection.select_rows(sql, "Alike pictures").each_with_object({}) do |(one, other), found|
        (found[one] ||= []) << other if Images::Fingerprint.parse(one)&.alike?(Images::Fingerprint.parse(other))
      end
    end

    def by_first(rows) = rows.each_with_object({}) { |(one, other), by| (by[one] ||= []) << other }

    # The products with a picture that has no fingerprint of today's version, or one that says too little (Images::Fingerprint#informative?).
    def incomparable
      @incomparable ||= ours.where("fingerprint IS NULL OR NOT (#{CURRENT}) OR length(replace(('x' || substring(fingerprint FROM #{START} FOR 16))::bit(64)::text, '0', '')) NOT BETWEEN ? AND ?",
                                   Images::Fingerprint::MIN_BITS, Images::Fingerprint::MAX_BITS).distinct.pluck(:shopify_product_id).to_set
    end

    # { [ a listing's ID, the address of a picture ] => its print }, of the listings that show a picture of the shop.
    def shown_now = @shown_now ||= theirs.where(CURRENT).where(external_id: prints_of.keys).pluck(:external_id, :url, :fingerprint).to_h { |id, url, print| [ [ id, url ], print ] }

    # Every picture a listing showed that was asked for and will not be again soon.
    def done = @done ||= theirs.settled.pluck(:external_id, :url).to_set

    # { a product's ID => whether each of its pictures was read, or cannot be }
    def asked = @asked ||= ours.distinct.pluck(:shopify_product_id).index_with(true).merge!(ours.unread.distinct.pluck(:shopify_product_id).index_with(false))

    def ours = ShopPicture.all
    def theirs = CardPicture.where(supplier_id: @supplier&.id)
  end
end
