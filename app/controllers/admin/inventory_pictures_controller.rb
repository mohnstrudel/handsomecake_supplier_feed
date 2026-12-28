module Admin
  # The button "Read the shop's pictures" of the page "Shop inventory" (#165;
  # docs/SHOPIFY.md, "The pictures of the comparison"): a row of
  # shop_picture_readings and ShopPicturesJob, which reads the addresses of
  # the compared products' pictures by queries and each small picture once.
  # The request itself asks nobody, and nothing is written to the shop.
  class InventoryPicturesController < BaseController
    NOT_CONFIGURED = ShopPicturesJob::NOT_CONFIGURED
    UNDER_WAY = "The shop's pictures are being read already. This page shows how far it is when you open it again.".freeze
    ASKED = "Reading the shop's pictures. This runs in the background and may take an hour or two. You can go on working; nothing is written to the shop.".freeze

    def create
      return back(alert: NOT_CONFIGURED) unless FeedSettings.shopify_configured?

      reading = ShopPictureReading.request!(by: current_admin.email)
      return back(alert: UNDER_WAY) unless reading

      ShopPicturesJob.perform_later(reading.id)
      back(notice: ASKED)
    end

    private

    def back(**flash) = redirect_to(admin_shop_inventory_path(anchor: "pictures"), **flash)
  end
end
