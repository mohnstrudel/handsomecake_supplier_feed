module Admin
  # The panel "Pictures" of the page "Shop inventory" (#165; docs/SHOPIFY.md,
  # "The pictures of the comparison"): how many pictures of the shop's
  # compared products and of the supplier's listings were read, what could
  # not be read, and where a reading stands. From the database alone.
  class InventoryPictures
    # Why a picture could not be read, by the class of what went wrong.
    FAILURES = {
      "Http::NotFoundError" => "no longer there", "Http::ResponseTooLargeError" => "too large", "Images::TooLargeError" => "too large",
      "Images::NotAnImageError" => "not a picture", "Images::UnsupportedFormatError" => "not a picture", "Images::ProcessingError" => "damaged",
      "Http::UnsafeUrlError" => "at an address the app does not open", "Http::TooManyRedirectsError" => "at an address the app does not open",
      "Http::RequestFailedError" => "not answered", "Http::StatusError" => "not answered", "Images::PageInsteadError" => "not answered", "Interrupted" => "broken off",
      "Http::BlockedError" => "refused", "Http::RateLimitedError" => "refused", "Http::RobotsDisallowedError" => "refused"
    }.freeze

    Shop = Data.define(:pictures, :read, :failed, :products) do
      def due = pictures - read - failed.values.sum
    end

    # comparison: OlderProducts::Classes, whose catalogue names the supplier.
    def initialize(comparison)
      @supplier = comparison.catalogue.supplier
    end

    def reading = @reading ||= ShopPictureReading.latest
    def last_complete = @last_complete ||= ShopPictureReading.last_complete

    def shop
      @shop ||= begin
        counts = ShopPicture.group(Arel.sql("CASE WHEN read_at IS NULL THEN 'due' WHEN failure IS NULL THEN 'read' ELSE failure END")).count
        Shop.new(pictures: counts.values.sum, read: counts.fetch("read", 0), failed: counts.except("read", "due"), products: ShopPicture.distinct.count(:shopify_product_id))
      end
    end

    # The reading whose addresses are kept, and how many products had no picture in the shop then.
    def last_addressed = @last_addressed ||= ShopPictureReading.last_addressed
    def without = last_addressed&.without_pictures.to_a.size

    # CardPicture::Figures, or nil without exactly one active supplier.
    def cards = @cards ||= (CardPicture.figures(@supplier) if @supplier)

    # Until when no picture is asked for because the supplier's picture server refused one, or nil.
    def refused_until = @supplier && Synchronization::CardPictures.refused_until(@supplier)

    # Whether the supplier refused lately, so that no picture is asked for until a synchronisation went through.
    def held_back? = @supplier.present? && Shopify::ListingReading.held_back(@supplier).present?
  end
end
