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
  #
  # The older products the import does not know are compared with the
  # supplier's catalogue (#comparison, OlderProducts::Classes; #51, the
  # revised plan's second pull request). The list hands the comparison the
  # reading's products and takes each product's class back: five further
  # tabs, a filter by the reason a product is not clear, the verdict beside
  # each product, and the vendors of the vendors' page. The classes are
  # worked out anew for every request and stored nowhere.
  #
  # The stock file is worked out from the list as well (#variants and the
  # comparison, handed to InventoryFiles; docs/SHOPIFY.md, "The stock file").
  class InventoryList
    # The classes of the comparison, each with its words, in the order of their tabs.
    CLASS_WORDS = {
      "still_listed" => "Still listed", "no_longer_listed" => "No longer listed", "not_clear" => "Not clear",
      "left_out" => "Left out", "not_suppliers" => "Not this supplier's"
    }.freeze
    # The tabs, each with its words, in their order.
    TAB_WORDS = { "older" => "Older products", **CLASS_WORDS, "kept" => "Stock kept by the import", "without_stock" => "Sells without stock" }.freeze
    # Why a product is not clear, in a few words: the filter's choices and its chip.
    WHY_WORDS = {
      "near_cards" => "A listing shares part of the title", "several_cards" => "Several listings fit", "card_for_several" => "The listing fits several products",
      "card_taken" => "The listing belongs to another product", "card_missed" => "The listing may be gone",
      "name_alike" => "Name written almost the same", "studio_alike" => "Studio written almost the same",
      "title_order" => "Title may be the wrong way round", "unnamed_card" => "A listing does not name its figure",
      "studio_unknown" => "Studio not on the catalogue", "new_in_shop" => "Newer than the catalogue's readings",
      "title_form" => "Title without its studio", "studio_differs" => "Vendor and studio differ", "title_changed" => "Decided, then the title changed",
      "card_gone" => "Decided, then the listing went", "card_renamed" => "Decided, then the listing was renamed", "new_card" => "Decided, then a listing appeared", "no_basis" => "Catalogue not read twice"
    }.freeze
    OFFER_WORDS = { "yes" => "Yes", "no" => "No" }.freeze
    # The sort orders, each by its parameter; the product's ID settles a tie.
    SORTS = {
      "title" => "min(lower(product_title)) ASC",
      "vendor" => "min(lower(vendor)) ASC, min(lower(product_title)) ASC",
      "available" => "sum(coalesce(available, 0)) DESC, min(lower(product_title)) ASC"
    }.freeze
    SORT_WORDS = { "title" => "Title", "vendor" => "Vendor", "available" => "Available, most first" }.freeze
    # The filters a chip shows and removes, in their order. The tab has none.
    FILTERS = %w[q vendor status offer why].freeze
    PER_PAGE = 50

    # One product of the shop with its variants (ShopInventoryItem), in the
    # shop's order. link: the ShopProduct where the import knows the product.
    # known: { the shop's ID of a variant => ShopVariant } of its variants.
    # verdict: what the comparison says of the product
    # (OlderProducts::Classes::Verdict), nil for one that is not compared.
    Group = Data.define(:product_id, :items, :link, :known, :verdict) do
      def title = items.first.product_title
      def handle = items.first.handle
      def vendor = items.first.vendor
      def status = items.first.product_status
      def kept?(item) = known[item.shopify_variant_id]&.managed? == true
      # Taken in for its stock alone (#51; docs/SHOPIFY.md).
      def taken_in? = link&.prepared_product&.stock_only? == true
      def paired?(item) = known.key?(item.shopify_variant_id)
    end

    Figures = Data.define(:products, :variants, :kept, :continuing, :untracked, :without_stock, :not_stocked)

    # A variant of the reading as the stock file takes it
    # (InventoryFiles::Plan), with whether the import keeps its stock or
    # knows its product.
    Variant = Data.define(:product_id, :variant_id, :handle, :title, :position, :sku, :options, :policy, :tracked, :stocked, :available, :on_hand, :committed, :kept, :linked) do
      def continues? = policy == "CONTINUE"
      # What is on hand and neither available nor committed (damaged, set aside, …); nil where the location does not stock the variant.
      def unavailable = (on_hand - available - committed if stocked)
      def option_values
        values = options.filter_map { |option| option["value"] }
        values.join(" / ") unless values == [ "Default Title" ] || values.empty?
      end
    end
    VARIANT_COLUMNS = %i[shopify_product_id shopify_variant_id handle product_title position sku options inventory_policy tracked stocked available on_hand committed].freeze

    # A vendor of the compared products, for the vendors' page: how many of
    # them it has, how many cards the catalogue shows of the studio (nil
    # without a basis), whether a walk ever kept one, and the word that holds.
    Vendor = Data.define(:name, :products, :cards, :known, :decision) do
      def not_suppliers? = decision&.not_suppliers == true
    end

    attr_reader :reading, :tab, :q, :vendor, :status, :offer, :why, :sort

    def initialize(params, reading: ShopInventoryReading.current)
      params = params.to_h.transform_keys(&:to_s)
      @reading = reading
      @q, @vendor = %w[q vendor].map { |name| text(params[name]) }
      @tab = known(params["tab"], TAB_WORDS.keys)
      @status = known(params["status"], statuses)
      @offer = known(params["offer"], OFFER_WORDS.keys)
      @why = known(params["why"], WHY_WORDS.keys)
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

    # What the comparison with the supplier's catalogue says of the older
    # products the import does not know: the reading's products, handed to
    # OlderProducts::Classes with the catalogue as it stands.
    def comparison = @comparison ||= OlderProducts::Classes.new(shop_products, catalogue: OlderProducts::Catalogue.of_shop)

    # The products classed "still listed", whatever the filters, each with
    # its variants and its verdict: what the page "Take in for the stock"
    # works out from (OlderProducts::TakeIns).
    def still_listed = groups(comparison.ids("still_listed"))

    # { the shop's ID of a variant => its row }, of those among them that the
    # shop sells without stock: for a remark beside a take-over (#51).
    def selling_without_stock(ids) = items.selling_without_stock.where(shopify_variant_id: ids).index_by(&:shopify_variant_id)

    # Every variant of the reading, whatever the filters: what the stock file
    # and the check after its import are worked out from (InventoryFiles).
    def variants
      @variants ||= begin
        kept = kept_variants.pluck(:shopify_variant_id).to_set
        linked = linked_products
        items.order(:id).pluck(*VARIANT_COLUMNS).map { |row| Variant.new(*row, kept.include?(row[1]), linked.include?(row[0])) }
      end
    end

    # The vendors of the compared products, and those a word holds for, by their names.
    def vendors
      compared = comparison.verdicts.values.group_by { |verdict| verdict.product.vendor }
      standing = VendorDecision.current
      catalogue = comparison.catalogue
      (compared.keys | standing.select { |_, decision| decision.not_suppliers }.keys).sort_by { |name| [ name.downcase, name ] }.map do |name|
        keys = OlderProducts::Fit.keys([ name ])
        Vendor.new(name: name, products: compared.fetch(name, []).size, cards: (catalogue.cards(keys).size if catalogue.basis?),
                   known: keys.any? { |key| catalogue.known?(key) }, decision: standing[name])
      end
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
      scope = scope.where(shopify_product_id: comparison.ids_for(@why)) if @why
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
      when *CLASS_WORDS.keys then scope.where(shopify_product_id: comparison.ids(tab))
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
        Group.new(product_id: id, items: rows.fetch(id), link: links[id], known: known.slice(*rows.fetch(id).map(&:shopify_variant_id)), verdict: comparison[id])
      end
    end

    # The products the import knows, but for those taken in for their stock
    # whose stock is still the shop's: nothing else would lower these when
    # the supplier stops, so they stay in the comparison and the stock file.
    def linked_products = ShopProduct.where.not(id: ShopProduct.awaiting_take_over.select(:id)).pluck(:shopify_product_id).to_set

    # Every product of the reading as the comparison takes it: its title and
    # vendor, whether the import keeps a variant of it or knows its listing,
    # and when a reading first found it.
    def shop_products
      kept = items.where(shopify_variant_id: kept_variants).distinct.pluck(:shopify_product_id).to_set
      linked = linked_products
      first_read = ShopProductSighting.times
      items.group(:shopify_product_id).order(:shopify_product_id).pluck(:shopify_product_id, Arel.sql("MIN(product_title)"), Arel.sql("MIN(vendor)")).map do |id, title, vendor|
        OlderProducts::Classes::Product.new(id: id, title: title, vendor: vendor, kept: kept.include?(id), linked: linked.include?(id), first_read_at: first_read[id])
      end
    end
  end
end
