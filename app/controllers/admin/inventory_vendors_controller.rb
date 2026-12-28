module Admin
  # The vendors' page of "Shop inventory" (#51, #162; docs/SHOPIFY.md, "The
  # older products and the supplier's catalogue"): the vendors of the shop's
  # older products, each with one word a person can say of it: not this
  # supplier's, the supplier lists nothing of this studio, or which studio it
  # is at the supplier. One save for the vendors of a page. Only a person
  # says so; nothing here or elsewhere says a word by code.
  #
  # The page reads the database only (Admin::InventoryVendorList). The save
  # adds rows to vendor_decisions (OlderProducts::Decisions) and nothing
  # else: no request, no job, no write to the shop. A vendor that is no longer
  # what the page showed is left alone, and the answer names it.
  class InventoryVendorsController < BaseController
    NO_READING = "The shop's inventory was not read yet, so there is no vendor to decide about.".freeze
    NOTHING = "Nothing was chosen, so nothing was saved.".freeze
    # How many vendors the answer names; a flash is a cookie.
    NAMED = 4

    def show
      @list = InventoryList.new({})
      @vendor_list = InventoryVendorList.new(request.query_parameters, list: @list)
      @vendors = @vendor_list.page(text_param(:page))
      @pagination = @vendor_list.pagination
    end

    def update
      list = InventoryList.new({})
      back = admin_shop_inventory_vendors_path(InventoryVendorList.new(params.permit(:tab, :q).to_h, list: list).query.merge("page" => text_param(:page)).compact)
      return redirect_to(back, alert: NO_READING) unless list.reading

      result = OlderProducts::Decisions.new(by: current_admin.email).save_vendors(words, seen: seen) { InventoryList.new({}).vendors }
      EventLog.info("inventory.vendors_decided", admin: current_admin.id, saved: result.saved.size, changed: result.changed.size, refused: result.refused.size)
      redirect_to back, **answer(result)
    end

    private

    # The rows of the form that have a vendor's name.
    def entries
      given = params[:vendors]
      return [] unless given.is_a?(ActionController::Parameters)

      given.values.grep(ActionController::Parameters).select { |entry| entry[:name].is_a?(String) }
    end

    # { vendor => what was chosen for it }, of the vendors a person chose
    # something for (OlderProducts::Decisions#save_vendors). A studio that was
    # typed without its choice, or the choice without a studio, is no word:
    # it is refused and named.
    def words
      entries.to_h { |entry| [ entry[:name], choice(text(entry[:word]), text(entry[:studio])) ] }.compact
    end

    def choice(word, studio)
      return ("studio:" if studio.present?) if word.blank?

      word == "studio" ? "studio:#{studio}" : word
    end

    def seen = entries.to_h { |entry| [ entry[:name], text(entry[:seen]) ] }
    def text(value) = (value.strip if value.is_a?(String))

    def answer(result)
      return { notice: NOTHING } if result.saved.empty? && result.changed.empty? && result.refused.empty?

      left = [ (changed(result.changed) if result.changed.any?), (refused(result.refused) if result.refused.any?) ].compact
      { (left.any? ? :alert : :notice) => [ (saved(result.saved) if result.saved.any?), *left ].compact.join(" ") }
    end

    def saved(rows)
      by = rows.group_by(&:word)
      count = ->(word) { helpers.pluralize(by.fetch(word).size, "vendor") }
      products = helpers.pluralize(by.fetch("nothing_listed", []).sum { |row| row.products.size }, "product")
      parts = [
        ("#{count['not_suppliers']} marked as not this supplier's" if by["not_suppliers"]),
        ("the supplier lists nothing of #{count['nothing_listed']}: #{products} “No longer listed” now" if by["nothing_listed"]),
        ("#{count['known_as']} compared as the studio you named (“Decided” shows what became of its products)" if by["known_as"]),
        ("#{count['taken_back']} taken back: #{by['taken_back'].one? ? 'its' : 'their'} products are compared again" if by["taken_back"])
      ].compact
      "Saved: #{parts.join('; ')}."
    end

    def changed(names)
      one = single?(names)
      "#{named(names)} #{one ? 'was' : 'were'} not saved: what the page showed of #{one ? 'it' : 'them'} had changed by the time you saved " \
        "(the shop or the catalogue was read again, or somebody else decided). Look at #{one ? 'it' : 'them'} again and choose once more."
    end

    def refused(names)
      "#{named(names)} #{single?(names) ? 'was' : 'were'} not saved, because the choice was not complete or is not possible. " \
        "For another studio, mark the choice and pick the studio from the list: the supplier's catalogue has to know it."
    end

    # Whether the names read as one: "Products without a vendor" do not.
    def single?(names) = names.one? && names.first.present?

    def named(names)
      shown = names.first(NAMED).map { |name| name.present? ? "“#{name.truncate(80)}”" : "Products without a vendor" }
      shown << "#{names.size - NAMED} more" if names.size > NAMED
      shown.to_sentence
    end
  end
end
