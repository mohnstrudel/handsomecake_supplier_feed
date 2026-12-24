module Admin
  # The one save of a page of "Shop inventory" under one of the comparison's
  # tabs (#51; docs/SHOPIFY.md, "The older products and the supplier's
  # catalogue"): what a person chose for the products of that page (which
  # card a product is, that the supplier no longer lists it, that it is left
  # out, or that an earlier word is taken back).
  #
  # It adds rows to older_product_decisions (OlderProducts::Decisions) and
  # nothing else: no link, no take-over, no stock, no job, no request, no
  # write to the shop. A row of the page that is no longer what the page
  # showed is left alone, and the answer says how many.
  class InventoryDecisionsController < BaseController
    NOTHING = "Nothing was chosen, so nothing was saved.".freeze

    def create
      list = InventoryList.new(params.permit(*InventoryList::FILTERS, :tab, :sort).to_h)
      result = OlderProducts::Decisions.new(by: current_admin.email).save_products(choices, seen: seen) { InventoryList.new({}).comparison }
      EventLog.info("inventory.products_decided", admin: current_admin.id, saved: result.saved.size, changed: result.changed.size, refused: result.refused.size)
      redirect_to admin_shop_inventory_path(list.query.merge("page" => text_param(:page)).compact.merge(anchor: "list")), **answer(result)
    end

    private

    # { the shop's ID of a product => what was chosen for it }, of the rows a choice was made for.
    def choices = by_product(params[:choice]).select { |_, choice| choice.present? }
    def seen = by_product(params[:seen])

    def by_product(given)
      return {} unless given.is_a?(ActionController::Parameters)

      given.to_unsafe_h.select { |number, value| number.match?(/\A\d+\z/) && value.is_a?(String) }.transform_keys { |number| ShopProduct.gid(number) }
    end

    def answer(result)
      left = result.changed.size + result.refused.size
      return { notice: NOTHING } if result.saved.empty? && left.zero?

      saved = "#{helpers.pluralize(result.saved.size, 'decision')} saved."
      return { notice: saved } if left.zero?

      { alert: "#{saved} #{helpers.pluralize(left, 'product')} #{left == 1 ? 'was' : 'were'} not saved: what the page showed of #{left == 1 ? 'it' : 'them'} had changed by the time you saved " \
               "(the shop or the catalogue was read again, or somebody else decided). Look at #{left == 1 ? 'it' : 'them'} again and choose once more." }
    end
  end
end
