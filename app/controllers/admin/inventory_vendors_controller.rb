module Admin
  # The vendors' page of "Shop inventory" (#51; docs/SHOPIFY.md, "The older
  # products and the supplier's catalogue"): the vendors of the shop's older
  # products, each with a tick a person sets where its products are not
  # this supplier's, and one save. Only a person says so; nothing here or
  # elsewhere ticks a vendor by code.
  #
  # The page reads the database only (Admin::InventoryList). The save adds
  # rows to vendor_decisions (OlderProducts::Decisions) and nothing else: no
  # request, no job, no write to the shop.
  class InventoryVendorsController < BaseController
    NO_READING = "The shop's inventory was not read yet, so there is no vendor to decide about.".freeze
    NOTHING = "Nothing changed: every vendor is marked as it was.".freeze

    def show
      @list = InventoryList.new({})
      @vendors = @list.vendors
    end

    def update
      list = InventoryList.new({})
      return redirect_to(admin_shop_inventory_vendors_path, alert: NO_READING) unless list.reading

      rows = OlderProducts::Decisions.new(by: current_admin.email).save_vendors(words, known: list.vendors.map(&:name))
      EventLog.info("inventory.vendors_decided", admin: current_admin.id, changed: rows.size)
      redirect_to admin_shop_inventory_vendors_path, notice: rows.any? ? saved(rows) : NOTHING
    end

    private

    # { vendor => whether its tick is set }, of the vendors whose tick the
    # person changed against what their page showed (was): a page opened
    # earlier does not take back what somebody else said since.
    def words
      given = params[:vendors]
      return {} unless given.is_a?(ActionController::Parameters)

      given.values.grep(ActionController::Parameters).select { |entry| entry[:name].is_a?(String) && entry[:was] != entry[:not_suppliers].to_s }
           .to_h { |entry| [ entry[:name], entry[:not_suppliers] == "1" ] }
    end

    def saved(rows)
      marked, back = rows.partition(&:not_suppliers).map(&:size)
      parts = [
        ("#{helpers.pluralize(marked, 'vendor')} marked as not this supplier's" if marked.positive?),
        ("#{helpers.pluralize(back, 'vendor')} taken back: #{back == 1 ? 'its' : 'their'} products are compared again" if back.positive?)
      ].compact
      "Saved: #{parts.join('; ')}."
    end
  end
end
