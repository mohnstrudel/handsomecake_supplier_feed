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
  # showed is left alone, and the answer says how many. Of products one
  # listing was chosen for together none is saved: the answer names them, and
  # each of their rows says why (flash[:twice], the products' numbers).
  class InventoryDecisionsController < BaseController
    NOTHING = "Nothing was chosen, so nothing was saved.".freeze
    # How many products the answer names; a flash is a cookie.
    NAMED = 4

    def create
      list = InventoryList.new(params.permit(*InventoryList::FILTERS, :tab, :sort).to_h)
      result = OlderProducts::Decisions.new(by: current_admin.email).save_products(choices, seen: seen) { InventoryList.new({}).comparison }
      EventLog.info("inventory.products_decided", admin: current_admin.id, saved: result.saved.size, changed: result.changed.size, refused: result.refused.size, twice: result.twice.size)
      flash[:twice] = result.twice.keys.map { |id| id[/\d+\z/] } if result.twice.any?
      redirect_to admin_shop_inventory_path(list.query.merge("page" => text_param(:page)).compact.merge(anchor: "list")), **answer(result)
    end

    private

    # { the shop's ID of a product => what was chosen for it }, of the rows a choice was made for.
    # confirm: the one product whose button "another statue" was pressed
    # beside the model's answers, which says what the choice "none" says.
    def choices
      confirmed = text_param(:confirm).to_s[/\A\d{1,18}\z/]
      by_product(:choice).merge(confirmed ? { ShopProduct.gid(confirmed) => "none" } : {}).select { |_, choice| choice.present? }
    end
    def seen = by_product(:seen)

    def by_product(name) = numbered_param(name).transform_keys { |number| ShopProduct.gid(number) }

    def answer(result)
      left = result.changed.size + result.refused.size
      return { notice: NOTHING } if result.saved.empty? && left.zero? && result.twice.empty?

      saved = "#{helpers.pluralize(result.saved.size, 'decision')} saved."
      return { notice: saved } if left.zero? && result.twice.empty?

      { alert: [ saved, (changed(left) if left.positive?), (twice(result.twice.values) if result.twice.any?) ].compact.join(" ") }
    end

    def changed(left)
      "#{helpers.pluralize(left, 'product')} #{left == 1 ? 'was' : 'were'} not saved: what the page showed of #{left == 1 ? 'it' : 'them'} had changed by the time you saved " \
        "(the shop or the catalogue was read again, or somebody else decided). Look at #{left == 1 ? 'it' : 'them'} again and choose once more."
    end

    def twice(titles)
      named = titles.first(NAMED).map { |title| "“#{title.truncate(120)}”" }
      named << "#{titles.size - NAMED} more" if titles.size > NAMED
      "#{titles.size} products were not saved, because you chose one listing for more than one of them: #{named.to_sentence}. A listing belongs to one product only. Choose it for the right one."
    end
  end
end
