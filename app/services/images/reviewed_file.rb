module Images
  # Whether a file that was fetched is the one a content review approved
  # (docs/AI.md, "The reviewed file"; #120).
  #
  # The supplier's image CDN compresses a file again after it was first
  # asked for, so one address gives other bytes at other times and edges
  # while the picture is the same. The verdict belongs to the origin's file,
  # which the origin names itself: its ETag. A fetched file is the reviewed
  # one where
  #
  # 1. its bytes have the SHA-256 that was reviewed, or
  # 2. the verdict keeps the hash the origin stated for the reviewed file
  #    (prepared_images.origin_hash), and the response that delivered this
  #    file states the same.
  #
  # Anything else is not shown to a model, and the content review is due
  # again (Images::ChangedError, Imports::Pipeline). A response without an
  # ETag vouches for nothing, and neither does a verdict without an origin
  # hash: then the bytes decide alone.
  #
  # That a file is not known to be the reviewed one does not make it another
  # picture. Which picture a row is of is the adapter's word: the key it
  # gives the image, independent of the rendition (product_images.image_key).
  # A new upload has another key, another row and no verdict. Within a row
  # a picture is proven to be another only where
  #
  # * the image is at the address its verdict was taken at
  #   (prepared_images.reviewed_url), and
  # * both hashes of the origin are known and differ (#another?).
  #
  # The hashes speak of the file at one address. Another address of the
  # same key is another rendition of the picture, or the same file with
  # other parameters: its bytes and its hash differ and prove nothing.
  # Between the reviewed file and a picture proven to be another lies what
  # nothing proves. The content review treats the three apart
  # (Ai::Tasks::ReviewGallery): a verdict that holds an image back is given
  # up only for a picture proven to be another.
  #
  # Where no file is in hand (a download failed, a file cannot be read),
  # the listing is all there is: #unchanged? says whether anything states
  # that the file changed since its review.
  module ReviewedFile
    WEAK = %r{\AW/}

    module_function

    # The hash an ETag states, as the origin's and a CDN's weak form of it
    # are compared (RFC 9110, weak comparison): without the quotes and the
    # mark of a weak validator, which a CDN sets when it changed the bytes
    # and not the content. nil where nothing is stated. A stored
    # product_images.content_hash reads the same way.
    def origin_hash(value)
      value.to_s.strip.sub(WEAK, "").delete('"').strip.presence
    end

    # reviewed: what the review approved (PreparedImage,
    # Ai::Tasks::ReviewGallery::Verdict); fetched: the file as it arrived
    # (Workspace::Entry, Download::Result). Both name sha256 and origin_hash.
    def same?(reviewed, fetched)
      return false if reviewed.sha256.blank? || fetched.sha256.blank?
      return true if fetched.sha256 == reviewed.sha256

      reviewed.origin_hash.present? && fetched.origin_hash.present? && fetched.origin_hash == reviewed.origin_hash
    end

    # Whether the image is at the address its verdict was taken at.
    # Nothing is known, and so nothing follows, where the verdict keeps no
    # address.
    def reviewed_address?(reviewed, image)
      reviewed.reviewed_url.present? && image.original_url.to_s == reviewed.reviewed_url
    end

    # Whether the fetched file is proven to be another picture than the one
    # the verdict is of: at the reviewed address, other bytes, and both
    # sides name a hash of the origin, and the two differ.
    def another?(reviewed, fetched, image)
      return false unless reviewed_address?(reviewed, image)
      return false if reviewed.sha256.present? && fetched.sha256 == reviewed.sha256

      reviewed.origin_hash.present? && fetched.origin_hash.present? && fetched.origin_hash != reviewed.origin_hash
    end

    # Whether nothing says that the file changed since its review, for an
    # image no file of which is in hand: it is at the reviewed address, and
    # the hash the listing states for it is not another. Where the verdict
    # keeps the origin's hash and the listing states one, the two are the
    # same. Where either is missing, that is no evidence either way, and
    # the listing must state what it stated when the verdict was taken
    # (prepared_images.listed_hash; nothing then and nothing now is the
    # same statement).
    def unchanged?(reviewed, image)
      return false unless reviewed_address?(reviewed, image)

      listed = origin_hash(image.content_hash)
      return listed == reviewed.origin_hash if listed && reviewed.origin_hash.present?

      listed == reviewed.listed_hash.presence
    end

    # The hashes of the origin that tell nothing in one listing: those two
    # different files of it are named by (different SHA-256, one hash). A
    # host that states one ETag for all its pictures vouches for none.
    # pairs: [[sha256, origin hash], ...]
    def shared(pairs)
      pairs.select { |sha256, hash| sha256.present? && hash.present? }.uniq.group_by(&:last).select { |_hash, files| files.size > 1 }.keys
    end
  end
end
