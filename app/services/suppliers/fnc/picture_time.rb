module Suppliers
  module Fnc
    # When a picture of a listing was uploaded, read from its address.
    #
    # The CDN's address of a product's picture ends in the Unix time of the
    # upload: …/products/21632/457211/6__90744.1796300199.png. The path is
    # the same in every rendition (`original`, `1280x1280`, `640w`, …), on
    # the catalog card as in the gallery.
    #
    # It is the upload of a picture and nothing else: the supplier states no
    # publication date. A pure function without a request, and without a
    # guess: nil for an address of any other form, for a picture of another
    # product (or of none, as in a description), and for a time that cannot
    # be one.
    #
    #   Suppliers::Fnc::PictureTime.call(url, external_id: "21632") # => 2026-12-03 12:16:39 UTC
    module PictureTime
      ADDRESS = %r{/products/(?<product_id>\d+)/\d+/[^/?#]+\.(?<time>\d{10})\.[a-z0-9]+(?:[?#]|\z)}i
      # BigCommerce opened in 2009: no picture of a shop of it is older.
      EARLIEST = Time.utc(2009, 1, 1).freeze

      module_function

      # now: the moment of the reading, which no upload is later than.
      def call(url, external_id:, now: Time.current)
        match = ADDRESS.match(url.to_s)
        return nil unless match && external_id.present? && match[:product_id] == external_id.to_s

        time = Time.zone.at(match[:time].to_i)
        time if time.between?(EARLIEST, now)
      end
    end
  end
end
