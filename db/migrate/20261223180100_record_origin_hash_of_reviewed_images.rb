require "digest"
require "json"

# The verdicts taken before prepared_images.origin_hash, reviewed_url and
# listed_hash existed (#120). The response that delivered a reviewed file is gone, and
# with it the hash the origin stated for it. What is left is the record of
# the step "image_review": its input names, for every image of the listing,
# the key, the address and content_hash, the ETag the synchronisation read.
# Where that record succeeded for the input as it is now, the review last
# ran with the address and the hash the listing states now, and no later
# reading of the listing stated another. Those verdicts, and only those,
# get the address as the one they were taken at, content_hash as the hash
# the listing stated then, and content_hash as their origin hash.
#
# The address is proven by that: a review judged, until now, a file it
# fetched from the image's address, or one an earlier download of that
# address delivered, and the listing's row forgets such a download when its
# address changes (ProductImage#file_replaced?).
#
# The hash is not proven by the record, in two cases, and neither the
# change log nor a date can tell them from the rest: the change log names an
# image by its key and its address (Synchronization::ContentState), and the
# time of the download that delivered the reviewed bytes is not kept
# (product_images.sha256_at is the last download's, which is another one
# exactly where the CDN compressed the file again).
#
# 1. The supplier replaced the picture at the same address after the
#    listing's check (reused up to IMAGE_CHECK_TTL, 30 days) and before the
#    review. The verdict is then of the new picture and gets the old one's
#    hash. A response that states that hash would be taken for the reviewed
#    file: an edge of the CDN that still serves the old file is enough.
# 2. The check stated no hash when the reviewed bytes were downloaded, or
#    another one before a check that stated none (h1, none, h2), and the
#    picture was replaced at the same address in between. A hash that
#    appears does not make the listing's row forget its download, so the
#    verdict of the earlier picture gets the later one's hash. It takes a
#    check answered without an ETag and one, IMAGE_CHECK_TTL later at the
#    earliest, answered with one.
#
# Both need a picture replaced under an address that names the image by the
# supplier's own ID; an upload gets a new ID, and with it a new row and no
# verdict. They are named here and in docs/AI.md, "The reviewed file",
# and not left out: what the dates could confirm is only that no check was
# made since the image's row or its hash column exist, which leaves out
# every image checked again since, whatever its file.
#
# A hash that two different files of one listing share names neither (a
# host that states one ETag for all it serves): those verdicts get none as
# their origin hash. They keep it as what the listing stated.
#
# What is written is bound to the file it is written for (seen_sha256 =
# sha256). A process of the release before this one that reviews an image
# after this ran writes another sha256 and knows none of these columns:
# they count no longer then (PreparedImage#facts_hold?), and the next
# review writes them anew. What is left is a process of that release that
# writes another file and then the first one again while the two releases
# run side by side: the facts would count again for bytes they were true
# of, at an address that may have moved in between.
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

      files = select_rows("SELECT product_image_id, sha256 FROM prepared_images WHERE prepared_product_id = #{Integer(prepared_id)}").to_h
      stated = images.to_h { |image_id, _key, _url, content_hash| [ image_id, origin_hash(content_hash) ] }
      untold = shared(stated.map { |image_id, hash| [ files[image_id], hash ] })

      images.each do |image_id, _key, url, _content_hash|
        row = "prepared_product_id = #{Integer(prepared_id)} AND product_image_id = #{Integer(image_id)}"
        hash = stated[image_id]
        execute(<<~SQL.squish)
          UPDATE prepared_images SET reviewed_url = #{quote(url)}, listed_hash = #{hash ? quote(hash) : 'NULL'}, seen_sha256 = sha256
          WHERE #{row} AND reviewed_url IS NULL
        SQL
        next if hash.nil? || untold.include?(hash)

        execute(<<~SQL.squish)
          UPDATE prepared_images SET origin_hash = #{quote(hash)}
          WHERE #{row} AND sha256 IS NOT NULL AND origin_hash IS NULL AND seen_sha256 = sha256
        SQL
      end
    end
  end

  # The columns go with the migration before this one.
  def down; end

  private

  # Imports::Fingerprint.digest of Imports::Steps::ReviewImages#input.
  def digest(images)
    Digest::SHA256.hexdigest(JSON.generate([ [ "images", images.map { |_id, key, url, content_hash| [ key, url, content_hash ] } ] ]))
  end

  # Images::ReviewedFile.shared: the hashes two different files are named by.
  def shared(pairs)
    pairs.select { |sha256, hash| sha256 && hash }.uniq.group_by(&:last).select { |_hash, named| named.size > 1 }.keys
  end

  # Images::ReviewedFile.origin_hash.
  def origin_hash(value)
    text = value.to_s.strip.sub(WEAK, "").delete('"').strip
    text.empty? ? nil : text
  end
end
