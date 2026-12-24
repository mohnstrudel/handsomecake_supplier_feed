# The hash the origin states for the file a content review approved (#120;
# docs/AI.md, "The reviewed file"): the ETag of the response that delivered
# the reviewed bytes, without quotes and without the mark of a weak
# validator. The supplier's CDN compresses a file again after it was first
# asked for, so the bytes of one picture vary while this hash stays; a file
# whose response states it is the reviewed picture (Images::ReviewedFile).
# It is kept with the verdict, never on the supplier's image row. No row is
# changed here: without it the bytes decide alone, as before.
#
# reviewed_url is the address the image had when its verdict was taken, and
# listed_hash the hash the listing stated for it then
# (product_images.content_hash, read as Images::ReviewedFile.origin_hash).
# The hashes of the origin speak of the file at one address: at another
# rendition of the picture they prove nothing. And an approval stands
# through a failed download only where the address is the reviewed one and
# the listing's hash has not become another
# (Images::ReviewedFile.unchanged?).
#
# seen_sha256 binds the three to the file they were written for: they count
# only while it is the row's sha256 (PreparedImage#facts_hold?). Code that
# does not know them, a process still running the release before this one,
# writes another sha256 and leaves them as they are: they must not go on
# speaking for the new file.
class AddOriginHashToPreparedImages < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_images, :origin_hash, :string
    add_column :prepared_images, :reviewed_url, :text
    add_column :prepared_images, :listed_hash, :string
    add_column :prepared_images, :seen_sha256, :string, limit: 64
  end
end
