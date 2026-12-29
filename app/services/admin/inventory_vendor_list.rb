module Admin
  # The list of the vendors' page (/admin/shop_inventory/vendors; #51, #162;
  # docs/SHOPIFY.md, "The older products and the supplier's catalogue"): the
  # vendors of the shop's older products (OlderProducts::Vendor) as a tab and
  # a search leave them, 50 a page. It is handed the list of the page "Shop
  # inventory" and counts nothing a second way. A value it does not know is
  # ignored.
  class InventoryVendorList
    # The tabs, each with its words. "All" is every vendor.
    TAB_WORDS = { "unknown" => "Not on the catalogue", "unclear" => "Others with products not clear", "said" => "Decided" }.freeze
    PER_PAGE = 50

    attr_reader :tab, :q, :pagination

    def initialize(params, list:)
      params = params.to_h.transform_keys(&:to_s)
      @list = list
      @tab = params["tab"] if TAB_WORDS.key?(params["tab"])
      @q = params["q"].strip.presence if params["q"].is_a?(String)
    end

    # { tab => how many vendors a click on it lists }, within the search.
    def tab_counts = @tab_counts ||= TAB_WORDS.keys.index_with { |name| found.count { |vendor| on?(vendor, name) } }
    def total = found.size

    # The vendors of one page: those whose products that are not clear have
    # units on offer first, most units first, then those with the most
    # products that are not clear, then by their names.
    def page(number)
      vendors = @tab ? found.select { |vendor| on?(vendor, @tab) } : found
      page = Page.of(number, total: vendors.size, per_page: PER_PAGE)
      @pagination = page.to_h
      page.cut(vendors.sort_by { |vendor| [ -vendor.units, -vendor.unclear.size, vendor.name.downcase, vendor.name ] })
    end

    # The studios of the catalogue a person can choose from (OlderProducts::Catalogue::Studio), by their names.
    def studios = @list.comparison.catalogue.studios.values

    # The list's address as the values it took leave it.
    def query = { "tab" => @tab, "q" => @q }.compact

    private

    def found
      @found ||= @list.vendors.values.select { |vendor| @q.nil? || vendor.name.downcase.include?(@q.downcase) }
    end

    def on?(vendor, tab)
      case tab
      when "said" then vendor.word.present?
      # Where a word may settle several products: nothing was said yet, or what was said does not count for every product.
      when "unknown" then vendor.unclear.any? && !vendor.on_catalogue? && (vendor.word.nil? || vendor.unlisted.any?)
      when "unclear" then vendor.unclear.any? && !on?(vendor, "unknown")
      end
    end
  end
end
