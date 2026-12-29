# A picture of a product of the shop that is compared with the supplier's
# catalogue, or was taken in for its stock (#165, #170; docs/SHOPIFY.md, "The pictures of the comparison"): its
# place among the product's pictures, the address of a small rendition as
# the shop's API gave it, and its visual fingerprint. No picture is kept.
#
# Written by ShopPicturesJob alone: all rows are replaced by a complete
# reading of the addresses (.replace!), a picture whose address did not
# change keeps its fingerprint, and the others are then asked for one by one
# in the order of their rows, those that could not be read before last, so
# that one picture never keeps the others from being read. Read by the page
# "Shop inventory", and for a product taken in for its stock as the photos
# a successor listing is recognised by (Imports::Successors::TakenIn).
class ShopPicture < ApplicationRecord
  # How many rows one INSERT carries.
  SLICE = 1_000

  scope :due, -> { where(read_at: nil) }

  class << self
    # Puts these pictures in the place of all there were: { product's ID =>
    # [ Shopify::Pictures::Picture ] }, in the order they shall be asked for.
    # What could not be read before is asked for again, after all others.
    def replace!(found)
      transaction do
        known = where("fingerprint LIKE ?", "#{Images::Fingerprint::VERSION}:%").pluck(:shopify_product_id, :url, :fingerprint, :read_at).to_h { |id, url, print, at| [ [ id, url ], [ print, at ] ] }
        failed = where.not(failure: nil).pluck(:shopify_product_id, :url).to_set
        delete_all
        rows = found.flat_map do |id, pictures|
          pictures.map do |picture|
            print, at = known[[ id, picture.url ]]
            { shopify_product_id: id, media_id: picture.media_id, position: picture.position, url: picture.url, fingerprint: print, read_at: at }
          end
        end
        rows.partition { |row| !failed.include?(row.values_at(:shopify_product_id, :url)) }.flatten.each_slice(SLICE) { |slice| insert_all!(slice) }
        rows.size
      end
    end
  end
end
