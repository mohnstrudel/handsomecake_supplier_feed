# The hash the origin states for the file a content review approved (#120;
# docs/AI.md, "The reviewed file"): the ETag of the response that delivered
# the reviewed bytes, without quotes and without the mark of a weak
# validator. The supplier's CDN compresses a file again after it was first
# asked for, so the bytes of one picture vary while this hash stays; a file
# whose response states it is the reviewed picture (Images::ReviewedFile).
# It is kept with the verdict, never on the supplier's image row. No row is
# changed here: without it the bytes decide alone, as before.
#
# reviewed_url is the address the image had when its verdict was taken.
# Another address is one of the two proofs that a picture is another
# (Images::ReviewedFile.other_address?); without it nothing is proven.
class AddOriginHashToPreparedImages < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_images, :origin_hash, :string
    add_column :prepared_images, :reviewed_url, :text
  end
end
