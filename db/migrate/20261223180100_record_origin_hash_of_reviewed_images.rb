require "digest"
require "json"

# The verdicts taken before prepared_images.origin_hash existed (#120). The
# response that delivered a reviewed file is gone, and with it the hash the
# origin stated for it. What is left is the record of the step
# "image_review": its input names, for every image of the listing, the key,
# the address and content_hash, the ETag the synchronisation read. Where
# that record succeeded for the input as it is now, content_hash is still
# the hash the review ran with, and no later reading of the listing stated
# another. Those verdicts, and only those, get it as their origin hash.
#
# Not proven by the record: that the reviewed bytes were of the file that
# hash names. They were, unless the supplier replaced the picture at the
# same address between the reading of the listing and the review. Even then
# a response would have to state the old hash again, the old picture put
# back, to be taken for the reviewed file.
#
# Every other verdict stays without one: its file counts as the reviewed
# one by its bytes alone, and where they differ the content review is due
# again by itself (Imports::Pipeline). The digest is worked out here as the
# step works it out at this version
# (spec/db/record_origin_hash_of_reviewed_images_spec.rb compares them): a
# migration does not follow the step's later changes. No request, no model,
# no job; rows of the supplier are read only.
class RecordOriginHashOfReviewedImages < ActiveRecord::Migration[8.1]
  WEAK = %r{\AW/}

  def up
    reviews = select_rows(<<~SQL.squish)
      SELECT steps.prepared_product_id, steps.input_fingerprint, sources.product_id
      FROM import_steps AS steps
      JOIN prepared_product_sources AS sources ON sources.prepared_product_id = steps.prepared_product_id AND sources.role = 'primary'
      WHERE steps.name = 'image_review' AND steps.status = 'succeeded'
      ORDER BY steps.prepared_product_id
    SQL

    reviews.each do |prepared_id, fingerprint, product_id|
      images = select_rows("SELECT id, image_key, original_url, content_hash FROM product_images WHERE product_id = #{Integer(product_id)} ORDER BY position, id")
      next unless digest(images) == fingerprint

      images.each do |image_id, _key, _url, content_hash|
        hash = origin_hash(content_hash) or next

        execute(<<~SQL.squish)
          UPDATE prepared_images SET origin_hash = #{quote(hash)}
          WHERE prepared_product_id = #{Integer(prepared_id)} AND product_image_id = #{Integer(image_id)} AND sha256 IS NOT NULL AND origin_hash IS NULL
        SQL
      end
    end
  end

  # The column goes with the migration before this one.
  def down; end

  private

  # Imports::Fingerprint.digest of Imports::Steps::ReviewImages#input.
  def digest(images)
    Digest::SHA256.hexdigest(JSON.generate([ [ "images", images.map { |_id, key, url, content_hash| [ key, url, content_hash ] } ] ]))
  end

  # Images::ReviewedFile.origin_hash.
  def origin_hash(value)
    text = value.to_s.strip.sub(WEAK, "").delete('"').strip
    text.empty? ? nil : text
  end
end
