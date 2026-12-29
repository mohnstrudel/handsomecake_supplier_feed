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
# "Shop inventory" and its comparison, and for a product taken in for its
# stock as the photos a successor listing is recognised by
# (Imports::Successors::TakenIn).
#
# A failure is an answer about the picture (it is gone, it is no picture, it
# is too large), or none (NO_ANSWER): a timeout, a 5xx, a web page in its
# place, a refusal, a reading that broke off. A picture without an answer
# counts as not read (.read?), however often it was asked for. What was not
# answered (.unanswered) is asked for again within the same reading, once all
# others were, ATTEMPTS times in all and AGAIN_AFTER apart; the next reading
# asks for everything without a fingerprint anew.
class ShopPicture < ApplicationRecord
  # How many rows one INSERT carries.
  SLICE = 1_000

  UNANSWERED = Images::SmallFile::UNANSWERED.map(&:name).freeze
  NO_ANSWER = [ "Interrupted", *UNANSWERED, *Images::SmallFile::REFUSALS.map(&:name) ].freeze
  ATTEMPTS = 3
  AGAIN_AFTER = 4.minutes

  scope :due, -> { where(read_at: nil) }
  # "Interrupted" is not among them: that picture may have ended the process.
  # Those not read, by the rule of .read?.
  scope :unread, -> { where(failure: NO_ANSWER).or(where(failure: nil).where("fingerprint IS NULL OR fingerprint NOT LIKE ?", "#{Images::Fingerprint::VERSION}:%")) }
  scope :unanswered, -> { where(failure: UNANSWERED).where(attempts: ...ATTEMPTS) }

  class << self
    # Whether a picture was read, or cannot be: one of an earlier version of the fingerprint, or without an answer, was not.
    def read?(fingerprint, failure) = failure ? NO_ANSWER.exclude?(failure) : fingerprint.to_s.start_with?("#{Images::Fingerprint::VERSION}:")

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
        TableStatistics.refresh!(self)
        rows.size
      end
    end
  end
end
