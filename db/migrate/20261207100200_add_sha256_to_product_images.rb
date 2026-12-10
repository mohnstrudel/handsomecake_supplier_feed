# SHA-256 of the bytes served at original_url, recorded when the image was
# last downloaded. (content_hash is the CDN's ETag from a HEAD request, which
# identifies a file at the CDN but is not a hash of its content.)
class AddSha256ToProductImages < ActiveRecord::Migration[8.1]
  def change
    add_column :product_images, :sha256, :string, limit: 64
    add_column :product_images, :sha256_at, :datetime
    add_index :product_images, :sha256, where: "sha256 IS NOT NULL"
  end
end
