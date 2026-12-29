module Images
  # The small pictures of the comparison of the shop's older products (#165)
  # as Images::Workspace takes them: for as long as a model is asked about
  # them, each fetched once from the address that is stored, and gone with
  # the workspace. The shop's come from Shopify's picture server, the
  # listings' from the supplier's, each through its own client
  # (Images::SmallFile).
  class ComparedPictures
    # side: "shop" or "listing". original_url: the stored address. What else
    # the content review asks of an image is not known: it is told by its
    # bytes alone.
    Picture = Data.define(:side, :original_url) do
      def id = Digest::SHA256.hexdigest(original_url)[0, 24]
      def sha256 = nil
      def content_hash = nil
    end

    def initialize(supplier)
      @files = { "shop" => SmallFile.of_shop, "listing" => SmallFile.of_supplier(supplier) }
    end

    # As Images::Download#call.
    def call(picture)
      @files.fetch(picture.side).file(picture.original_url) do |path, sha256, bytes|
        yield Download::Result.new(image: picture, path: path, sha256: sha256, byte_size: bytes, content_type: nil)
      end
    end
  end
end
