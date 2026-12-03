require "zlib"
require "digest"

# Latest raw supplier response for a product, stored compressed in PostgreSQL so
# that the parser can be re-run without another request to the supplier.
class ProductSnapshot < ApplicationRecord
  belongs_to :product, inverse_of: :snapshot

  validates :url, :fetched_at, presence: true

  def self.store!(product, source)
    snapshot = find_or_initialize_by(product: product)
    snapshot.assign_source(source)
    snapshot.save!
    snapshot
  rescue ActiveRecord::RecordNotUnique
    retry
  end

  def assign_source(source)
    body = source.body.to_s
    self.url = source.url
    self.http_status = source.status
    self.body_gzip = Zlib.gzip(body)
    self.body_bytesize = body.bytesize
    self.body_sha256 = Digest::SHA256.hexdigest(body)
    self.auxiliary = source.auxiliary || {}
    self.fetched_at = source.fetched_at || Time.current
  end

  def body
    Zlib.gunzip(body_gzip).force_encoding(Encoding::UTF_8)
  end

  def to_source
    Suppliers::ProductSource.new(url: url, status: http_status, body: body, auxiliary: auxiliary, fetched_at: fetched_at)
  end
end
