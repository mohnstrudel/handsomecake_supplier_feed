module Admin
  # How a list says whether a listing is in the shop (Admin::ShopLinks): one
  # sentence, the mark's tooltip and its text for screen readers.
  module ShopLinksHelper
    def shop_link_text(entry)
      return "Not in the shop: not prepared yet" unless entry.prepared?
      return "Not in the shop" unless entry.in_shop?

      status = entry.status ? "#{entry.status.downcase}, read #{entry.read_at.utc.strftime('%-d %b %Y %H:%M UTC')}" : "status not read yet"
      "In the shop: #{status}, #{entry.created? ? 'created by the import' : 'the shop had it'}"
    end
  end
end
