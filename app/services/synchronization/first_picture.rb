module Synchronization
  # products.first_picture_at: the earliest upload time in the addresses of
  # the listing's own pictures the app has stored or seen (#114). It is not
  # a date the supplier states, and nothing calls it a publication date.
  #
  # It only ever moves earlier: a picture the supplier replaces has a later
  # time and changes nothing. It is no change of the product either: it is
  # not part of ContentState, and setting it records nothing and moves no
  # content_changed_at.
  #
  # Written where the card's stub is made (CatalogSync), where a known card
  # is seen again (CatalogSync), where the product page is stored
  # (ProductPersister), where two rows of one product are merged
  # (ProductIdentity, ProductSync), and by the backfill (.backfill).
  module FirstPicture
    # The address columns of a gallery picture, in a stored row
    # (ProductImage) and in parsed data (Suppliers::ImageData) alike.
    ADDRESSES = %i[original_url source_url zoom_url thumbnail_url].freeze

    Backfill = Data.define(:listings, :dated, :undated, :written, :old_at_first_sight)

    module_function

    # The earliest upload time the supplier's adapter reads from the
    # addresses, or nil. No request.
    def read(supplier, external_id:, urls:, now: Time.current)
      adapter = Suppliers::Registry.adapter_class(supplier.adapter)
      urls.compact.uniq.filter_map { |url| adapter.picture_uploaded_at(url, external_id: external_id, now: now) }.min
    end

    # Every address of the pictures of a gallery.
    def addresses(images) = images.flat_map { |image| ADDRESSES.map { |name| image.public_send(name) } }

    # Writes the time where the row has none or a later one, compared by the
    # database, so that a row loaded earlier never moves it later. No
    # updated_at, no change row. Returns whether it wrote.
    def note(product, time)
      return false if time.nil?

      Product.where(id: product.id).where("first_picture_at IS NULL OR first_picture_at > ?", time).update_all(first_picture_at: time).positive?
    end

    # The listings the app has, from the addresses it stored: the thumbnail
    # and the gallery. No request, and it may be repeated
    # (bin/rails suppliers:picture_dates). published_at stays as it is:
    # what was published stays where the readers of the feeds saw it.
    def backfill(scope = Product.all)
      written = 0
      scope.includes(:supplier, :images).find_each do |product|
        written += 1 if note(product, read(product.supplier, external_id: product.external_id, urls: [ product.thumbnail_url, *addresses(product.images) ]))
      end
      dated = scope.where.not(first_picture_at: nil).count
      total = scope.count
      Backfill.new(listings: total, dated: dated, undated: total - dated, written: written, old_at_first_sight: scope.old_at_first_sight.count)
    end
  end
end
