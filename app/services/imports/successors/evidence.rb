module Imports
  module Successors
    # What the photos of a product of the shop and of a new listing say
    # (owner, 2026-12-13, on #20: our own fingerprints first; on #68: after
    # the title, Titles). It reads the database; it sends no request and
    # asks no model.
    #
    # The photos of a side are the approved images of its prepared product
    # that have a SHA-256: all of them, not only the first few. A photo that
    # is not approved is never evidence.
    #
    # 1. Identical files: a SHA-256 both sides have, each value once.
    #    SAME_FILES of them carry a join.
    # 2. Similar photos: a photo the supplier saved again, by its visual
    #    fingerprint (Images::Fingerprint#alike?): pairs that are not
    #    identical, one to one, the smallest distance first. Identical and
    #    similar photos together, ALIKE of them, carry a join. A similar
    #    photo counts for less than an identical file: bytes that agree are
    #    the same file, 64 bits of two studio photos can agree by chance.
    #
    # A product taken in for its stock (hold "stock_only"; #170) has no
    # approved photo, and nobody reviewed its old listing's. In their place
    # stand the pictures the shop itself shows of the product, as the reading
    # of "Shop inventory" stored them (shop_pictures, #165): a fingerprint
    # each and no file, so that they agree as similar photos and never as
    # identical ones. The new listing's side is as ever: approved photos.
    #
    # A photo other listings have is no evidence (a studio's banner, a size
    # chart, a notice about pre-orders): a SHA-256 another prepared product
    # has, whatever the status of its image, or a listing that is a source
    # of neither product; and a photo a fingerprint of another prepared
    # product is alike to. For a product taken in for its stock also a
    # picture the shop shows of another product. A prepared product that was joined into one of
    # the two is not another. A photo without a fingerprint is no evidence,
    # for or against.
    #
    # The thresholds are the code's, not settings (owner, 2026-12-13).
    class Evidence
      VERSION = "1".freeze
      SAME_FILES = 2
      ALIKE = 3
      # The 16 hex digits of a fingerprint's 64 bits in five pieces (offset,
      # length): two fingerprints at most MAX_DISTANCE (4) bits apart agree in
      # one piece at least, so that the database can look for the few rows
      # worth comparing.
      PIECES = [ [ 0, 3 ], [ 3, 3 ], [ 6, 3 ], [ 9, 3 ], [ 12, 4 ] ].freeze

      # id: the approved image's, or the shop's ID of one of its pictures
      # (media_id: the rows are written anew with each reading); sha256: nil
      # for a picture of the shop.
      Photo = Data.define(:id, :sha256, :print)

      # old_photos, new_photos: the approved photos of each side; identical
      # and similar: pairs of photos [old, new]; shared: how many files were
      # left out because other listings have them; shared_similar: how many
      # similar pairs were left out because a photo of another product is
      # alike to one of the two; from_shop: the old photos are the pictures
      # the shop shows, of a product taken in for its stock.
      Result = Data.define(:old_photos, :new_photos, :identical, :similar, :shared, :shared_similar, :from_shop) do
        def initialize(from_shop: false, **) = super

        def identical_count = identical.size
        def similar_count = similar.size
        def photos? = old_photos.any? && new_photos.any?

        # What carries a join, as far as the photos go: "identical_photos",
        # "similar_photos" or nil.
        def carries
          return "identical_photos" if identical_count >= SAME_FILES

          "similar_photos" if identical_count + similar_count >= ALIKE
        end

        # successor_candidates.evidence
        def to_h
          {
            "version" => VERSION,
            "photos" => { "old" => old_photos.size, "new" => new_photos.size },
            "fingerprinted" => { "old" => old_photos.count(&:print), "new" => new_photos.count(&:print) },
            "identical" => identical.map { |old, new| [ old.id, new.id ] },
            "similar" => similar.map { |old, new| [ old.id, new.id, old.print.distance(new.print) ] },
            "shared" => shared, "shared_similar" => shared_similar, "carries" => carries, **(from_shop ? { "old_from" => "shop" } : {})
          }
        end
      end

      # product: the prepared product of the shop; successor: the new listing's.
      def self.call(product, successor) = new(product, successor).call

      def self.photos(prepared)
        return shop_photos(prepared) if prepared.stock_only?

        prepared.images.select { |image| image.approved? && image.sha256.present? }
                .map { |image| Photo.new(id: image.id, sha256: image.sha256, print: Images::Fingerprint.parse(image.visual_hash)) }
      end

      # The shop's pictures of a product, in the shop's order; one it shows twice counts once.
      def self.shop_photos(prepared)
        TakenIn.pictures(prepared).pluck(:media_id, :fingerprint).uniq { |id, print| print || id }.map { |id, print| Photo.new(id: id, sha256: nil, print: Images::Fingerprint.parse(print)) }
      end

      def initialize(product, successor)
        @product = product
        @successor = successor
      end

      def call
        old_photos = self.class.photos(@product)
        new_photos = self.class.photos(@successor)
        files = (old_photos + new_photos).filter_map(&:sha256).uniq
        shared = shared_files(files)

        identical = identical_pairs(old_photos, new_photos, shared)
        paired = identical.flatten
        old_left = old_photos.reject { |photo| paired.include?(photo) || shared.include?(photo.sha256) }
        new_left = new_photos.reject { |photo| paired.include?(photo) || shared.include?(photo.sha256) }
        alike = alike_pairs(old_left, new_left)
        elsewhere = alike_elsewhere(alike.flatten.uniq)
        kept = alike.reject { |old, new| elsewhere.include?(old.id) || elsewhere.include?(new.id) }

        Result.new(
          old_photos: old_photos, new_photos: new_photos, identical: identical, similar: one_to_one(kept),
          shared: files.count { |sha256| shared.include?(sha256) }, shared_similar: alike.size - kept.size, from_shop: @product.stock_only?
        )
      end

      private

      # Prepared products that are not "another": the two, and those that
      # were joined into one of them.
      def own_ids
        @own_ids ||= [ @product.id, @successor.id ] +
                     SuccessorCandidate.where(status: "joined", prepared_product_id: [ @product.id, @successor.id ]).pluck(:successor_id)
      end

      def shared_files(sha256s)
        return Set.new if sha256s.empty?

        listings = PreparedProductSource.where(prepared_product_id: own_ids).select(:product_id)
        Set.new(PreparedImage.where(sha256: sha256s).where.not(prepared_product_id: own_ids).distinct.pluck(:sha256)) |
          ProductImage.where(sha256: sha256s).where.not(product_id: listings).distinct.pluck(:sha256)
      end

      def identical_pairs(old_photos, new_photos, shared)
        old_photos.reject { |photo| photo.sha256.nil? || shared.include?(photo.sha256) }.uniq(&:sha256).filter_map do |photo|
          match = new_photos.find { |other| other.sha256 == photo.sha256 }
          [ photo, match ] if match
        end
      end

      def alike_pairs(old_photos, new_photos)
        old_photos.select(&:print).product(new_photos.select(&:print)).select do |old, new|
          old.sha256 != new.sha256 && old.print.alike?(new.print)
        end
      end

      # The smallest distance first; a photo is in one pair at most.
      def one_to_one(pairs)
        used = Set.new
        pairs.sort_by { |old, new| [ old.print.distance(new.print), old.id, new.id ] }.each_with_object([]) do |(old, new), kept|
          next if used.include?(old.id) || used.include?(new.id)

          used << old.id << new.id
          kept << [ old, new ]
        end
      end

      # The IDs of those photos a fingerprint of another prepared product is
      # alike to. The database finds the rows that agree with one in a piece
      # (PIECES); Ruby compares them.
      def alike_elsewhere(photos)
        return Set.new if photos.empty?

        prints = near(PreparedImage.where.not(prepared_product_id: own_ids), "visual_hash", photos)
        prints += near(TakenIn.pictures_of_others(@product), "fingerprint", photos) if @product.stock_only?
        Set.new(photos.select { |photo| prints.any? { |print| print.alike?(photo.print) } }.map(&:id))
      end

      # The fingerprints of these rows that agree with one of the photos' in a piece.
      def near(rows, column, photos)
        start = Images::Fingerprint::VERSION.length + 1
        conditions = PIECES.map do |offset, length|
          values = photos.map { |photo| photo.print.to_s[start + offset, length] }.uniq
          rows.sanitize_sql_array([ "substring(#{column} from #{start + offset + 1} for #{length}) IN (?)", values ])
        end
        rows.where(rows.arel_table[column].matches("#{Images::Fingerprint::VERSION}:%", nil, true)).where(conditions.join(" OR ")).distinct.pluck(column).filter_map { |text| Images::Fingerprint.parse(text) }
      end
    end
  end
end
