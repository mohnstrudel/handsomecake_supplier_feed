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
  # picture. It is proven to be another only where
  #
  # * both hashes of the origin are known and differ (#another?), or
  # * the image's address is another than the one the verdict was taken at
  #   (prepared_images.reviewed_url, #other_address?), and the file that
  #   arrives from it is not the reviewed one (#same?).
  #
  # Between the two lies what nothing proves: other bytes, and a hash of
  # the origin missing on one side. The content review treats the three
  # apart (Ai::Tasks::ReviewGallery): a verdict that holds an image back is
  # given up only for a picture proven to be another.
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

    # Whether the fetched file is proven to be another picture than the one
    # the verdict is of: other bytes, and both sides name a hash of the
    # origin, and the two differ.
    def another?(reviewed, fetched)
      return false if reviewed.sha256.present? && fetched.sha256 == reviewed.sha256

      reviewed.origin_hash.present? && fetched.origin_hash.present? && fetched.origin_hash != reviewed.origin_hash
    end

    # Whether the image is at another address than the one its verdict was
    # taken at: the supplier put a file there, which is another picture
    # unless it is the reviewed one (#same?). Nothing is known, and so
    # nothing proven, where the verdict keeps no address.
    def other_address?(reviewed, image)
      reviewed.reviewed_url.present? && image.original_url.to_s != reviewed.reviewed_url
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
