require "digest"
require "tempfile"

module Images
  # Downloads one gallery image so that it can be hashed and looked at.
  #
  #   Images::Download.new(supplier).call(image) { |download| analyse(download.path) }
  #
  # The file exists only while the block runs. What is kept is the SHA-256 of
  # its bytes on the product_images row, so an image that was looked at once
  # is recognised again without a second download. Without a block only the
  # hash is recorded.
  #
  # The result names the hash the origin states for the file too, the
  # response's ETag (origin_hash, Images::ReviewedFile): the supplier's CDN
  # compresses a file again, so the bytes of one picture vary, and that hash
  # does not. It is kept with a content review's verdict
  # (prepared_images.origin_hash), never on the supplier's row.
  #
  # The request goes through the supplier's Http::Client: allow-list, SSRF
  # guard and rate limit apply as for every other request, and a file larger
  # than IMAGE_MAX_BYTES is refused while it is still arriving.
  #
  # record: false leaves the row as it is. bin/rails images:check
  # (Images::Check) hashes a file only to compare it with the one the
  # content review approved, and writes nothing.
  class Download
    Result = Data.define(:image, :path, :sha256, :byte_size, :content_type, :origin_hash) do
      def initialize(origin_hash: nil, **rest) = super
    end

    EXTENSIONS = {
      "image/jpeg" => ".jpg", "image/png" => ".png", "image/webp" => ".webp", "image/gif" => ".gif", "image/avif" => ".avif"
    }.freeze

    def initialize(supplier, http: nil, max_bytes: FeedSettings.image_max_bytes, record: true)
      @supplier = supplier
      @http = http || Http::Client.for_supplier(supplier)
      @max_bytes = max_bytes
      @record = record
    end

    def call(image)
      response = @http.get_binary(image.original_url, headers: { "Accept" => "image/*" }, max_bytes: @max_bytes)
      body = response.body
      type = response.content_type
      unless type.start_with?("image/") && body.bytesize.positive?
        raise NotAnImageError, "#{image.original_url} delivered #{type.presence || 'no content type'} (#{body.bytesize} bytes), not an image"
      end

      sha256 = Digest::SHA256.hexdigest(body)
      image.update_columns(sha256: sha256, sha256_at: Time.current) if @record
      EventLog.info("image.downloaded", supplier: @supplier.slug, product: image.product_id, image: image.id, bytes: body.bytesize)

      result = Result.new(
        image: image, path: nil, sha256: sha256, byte_size: body.bytesize, content_type: type,
        origin_hash: ReviewedFile.origin_hash(response.header("etag"))
      )
      return result unless block_given?

      Tempfile.create([ "image-#{image.id}-", EXTENSIONS.fetch(type, ".img") ], binmode: true) do |file|
        file.write(body)
        file.flush
        yield result.with(path: file.path)
      end
    end
  end
end
