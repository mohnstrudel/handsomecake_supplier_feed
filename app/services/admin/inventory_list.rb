module Admin
  # The list of the page "Shop inventory" (/admin/shop_inventory; #51;
  # docs/SHOPIFY.md, "The shop's inventory") as its filters leave it: the
  # products of the shop as the complete reading found them, each with its
  # variants, the numbers on the tabs and the reading's figures, from one
  # object, so that nothing is counted a second way. It reads the database
  # alone, and it is the one reader of what a reading stores
  # (shop_inventory_readings, shop_inventory_items). A value it does not
  # know is ignored, and so is an array or a hash: only a String counts.
  #
  # A filter and a tab choose products: a product that matches is listed
  # with all its variants. "Kept" is a variant whose stock the import keeps
  # (ShopVariant.managed), by the shop's ID of the variant; an older product
  # is one none of whose variants is kept.
  class InventoryList
    # The tabs, each with its words, in their order.
    TAB_WORDS = { "older" => "Older products", "kept" => "Stock kept by the import", "without_stock" => "Sells without stock" }.freeze
    OFFER_WORDS = { "yes" => "Yes", "no" => "No" }.freeze
    # The sort orders, each by its parameter; the product's ID settles a tie.
    SORTS = {
      "title" => "min(lower(product_title)) ASC",
      "vendor" => "min(lower(vendor)) ASC, min(lower(product_title)) ASC",
      "available" => "sum(coalesce(available, 0)) DESC, min(lower(product_title)) ASC"
    }.freeze
    SORT_WORDS = { "title" => "Title", "vendor" => "Vendor", "available" => "Available, most first" }.freeze
    # The filters a chip shows and removes, in their order. The tab has none.
    FILTERS = %w[q vendor status offer].freeze
    PER_PAGE = 50

    # One product of the shop with its variants (ShopInventoryItem), in the
    # shop's order. link: the ShopProduct where the import knows the product.
    # known: { the shop's ID of a variant => ShopVariant } of its variants.
    Group = Data.define(:product_id, :items, :link, :known) do
      def title = items.first.product_title
      def handle = items.first.handle
      def vendor = items.first.vendor
      def status = items.first.product_status
      def kept?(item) = known[item.shopify_variant_id]&.managed? == true
      def paired?(item) = known.key?(item.shopify_variant_id)
    end

    Figures = Data.define(:products, :variants, :kept, :continuing, :untracked, :without_stock, :not_stocked)

    attr_reader :reading, :tab, :q, :vendor, :status, :offer, :sort

    def initialize(params, reading: ShopInventoryReading.current)
      params = params.to_h.transform_keys(&:to_s)
      @reading = reading
      @q, @vendor = %w[q vendor].map { |name| text(params[name]) }
      @tab = known(params["tab"], TAB_WORDS.keys)
      @status = known(params["status"], statuses)
      @offer = known(params["offer"], OFFER_WORDS.keys)
      @sort = known(params["sort"], SORTS.keys) || "title"
    end

    # The statuses the reading's products have, as the shop names them.
    def statuses = @statuses ||= items.distinct.order(:product_status).pluck(:product_status)

    # { tab => the number of products a click on it lists }, within every
    # other filter that is set.
    def tab_counts = @tab_counts ||= TAB_WORDS.keys.index_with { |name| count(tabbed(filtered, name)) }

    # What "All" lists within the filters.
    def total = @total ||= count(filtered)

    # The number of products the tab and the filters leave.
    def size = @tab ? tab_counts.fetch(@tab) : total

    # The products of one page, and what the page links say.
    def page(number)
      pages = [ (size / PER_PAGE.to_f).ceil, 1 ].max
      number = number.to_i.clamp(1, pages)
      @pagination = { page: number, pages: pages, total: size, per_page: PER_PAGE }
      ids = tabbed(filtered, @tab).group(:shopify_product_id).order(Arel.sql("#{SORTS.fetch(@sort)}, shopify_product_id ASC"))
                                  .limit(PER_PAGE).offset((number - 1) * PER_PAGE).pluck(:shopify_product_id)
      groups(ids)
    end

    # Of the page last asked for.
    attr_reader :pagination

    # The whole reading in numbers, whatever the filters: products,
    # variants, variants whose stock the import keeps, variants that go on
    # selling when out of stock, variants whose stock is not counted,
    # products with a variant of either kind, and variants the location
    # does not stock.
    def figures
      return unless @reading

      @figures ||= Figures.new(
        products: @reading.products_count, variants: @reading.variants_count, kept: items.where(shopify_variant_id: kept_variants).count,
        continuing: items.where(inventory_policy: "CONTINUE").count, untracked: items.where(tracked: false).count,
        without_stock: count(tabbed(items, "without_stock")), not_stocked: items.where(stocked: false).count
      )
    end

    # The filters that are set, without the tab, in the order of FILTERS.
    def active = FILTERS.filter_map { |name| [ name, public_send(name) ] if public_send(name) }.to_h

    def filtered? = @tab.present? || active.any?

    # The list's address as the values it took leave it: what a tab, a chip
    # and a page link start from. The order only where it is not the default.
    def query = active.merge("tab" => @tab, "sort" => (@sort unless @sort == "title")).compact

    private

    def text(value) = (value.strip.presence if value.is_a?(String))
    def known(value, values) = (value if value.is_a?(String) && values.include?(value))

    def items = @reading ? ShopInventoryItem.where(shop_inventory_reading_id: @reading.id) : ShopInventoryItem.none
    def count(scope) = scope.distinct.count(:shopify_product_id)
    def like(value) = "%#{ShopInventoryItem.sanitize_sql_like(value)}%"

    # The shop's IDs of the variants whose stock the import keeps.
    def kept_variants = ShopVariant.managed.select(:shopify_variant_id)
    def products_with(scope) = scope.select(:shopify_product_id)

    # Every filter but the tab: the variants of the products that match.
    def filtered
      scope = items
      scope = scope.where("vendor ILIKE ?", like(@vendor)) if @vendor
      scope = scope.where(product_status: @status) if @status
      if @q
        found = items.where("product_title ILIKE :q OR handle ILIKE :q OR vendor ILIKE :q OR sku ILIKE :q", q: like(@q))
        scope = scope.where(shopify_product_id: products_with(found))
      end
      on_offer = products_with(items.where("available > 0"))
      case @offer
      when "yes" then scope.where(shopify_product_id: on_offer)
      when "no" then scope.where.not(shopify_product_id: on_offer)
      else scope
      end
    end

    def tabbed(scope, tab)
      kept = products_with(items.where(shopify_variant_id: kept_variants))
      case tab
      when "older" then scope.where.not(shopify_product_id: kept)
      when "kept" then scope.where(shopify_product_id: kept)
      when "without_stock" then scope.where(shopify_product_id: products_with(items.selling_without_stock))
      else scope
      end
    end

    # The products in the order of their IDs, each with all its variants.
    def groups(ids)
      return [] if ids.empty?

      rows = items.where(shopify_product_id: ids).order(:position, :id).group_by(&:shopify_product_id)
      links = ShopProduct.where(shopify_product_id: ids).includes(prepared_product: :sources).index_by(&:shopify_product_id)
      known = ShopVariant.where(shopify_variant_id: rows.values.flatten.map(&:shopify_variant_id)).index_by(&:shopify_variant_id)
      ids.map do |id|
        Group.new(product_id: id, items: rows.fetch(id), link: links[id], known: known.slice(*rows.fetch(id).map(&:shopify_variant_id)))
      end
    end
  end
end
