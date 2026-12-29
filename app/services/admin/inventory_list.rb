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
      "still_listed" => "Still listed", "no_longer_listed" => "No longer listed", "not_clear" => "Needs clarification",
      "left_out" => "Left out", "not_suppliers" => "Not this supplier's"
    }.freeze
    # The tabs, each with its words, in their order.
    TAB_WORDS = { "older" => "Older products", **CLASS_WORDS, "kept" => "Stock kept by the import", "without_stock" => "Sells without stock" }.freeze
    # Why a product is not clear, in a few words: the filter's choices and its chip.
    WHY_WORDS = {
      "near_cards" => "A listing shares part of the title", "several_cards" => "Several listings fit", "card_for_several" => "The listing fits several products",
      "card_taken" => "The listing belongs to another product", "card_missed" => "The listing may be gone",
      "name_alike" => "Name written almost the same", "studio_alike" => "Studio written almost the same",
      "title_order" => "Title may be the wrong way round", "franchise_card" => "A listing names the series only", "unnamed_card" => "A listing does not name its figure",
      "studio_unknown" => "Studio not on the catalogue", "new_in_shop" => "Newer than the catalogue's readings",
      "title_form" => "Title without its studio", "studio_differs" => "Vendor and studio differ", "not_at_studio" => "No listing found at the studio you named",
      "picture_name" => "Same picture, but another name",
      "picture_version" => "Same picture, perhaps another version or size", "picture_several" => "Several listings show its picture", "picture_taken" => "Same picture, another product's listing",
      "picture_other_studio" => "Same picture at another studio", "picture_elsewhere" => "Its picture is on another listing", "picture_found" => "Only a picture says it is listed",
      "title_changed" => "Decided, then the title changed",
      "card_gone" => "Decided, then the listing went", "card_renamed" => "Decided, then the listing was renamed", "new_card" => "Decided, then a listing appeared", "no_basis" => "Catalogue not read twice"
    }.freeze
    # How the code found the listing of a product that is still listed: only what is worth a look has a choice.
    FOUND_WORDS = { "picture" => "by its picture", "model" => "by the model" }.freeze
    FOUND_REASONS = { "picture" => "same_picture", "model" => "same_statue" }.freeze
    # What is known of the listings beside a product that needs clarification, though it gives no class.
    HINT_WORDS = { "others" => "Each fits another product", "model" => "Each is another statue to the model" }.freeze
    # Products with a picture in the shop that the content review did not approve on the way to the model: for a person to look at.
    REVIEW_WORDS = { "held_back" => "Held back a picture" }.freeze
    OFFER_WORDS = { "yes" => "Yes", "no" => "No" }.freeze
    # The sort orders, each by its parameter; the product's ID settles a tie.
    SORTS = {
      "title" => "min(lower(product_title)) ASC",
      "vendor" => "min(lower(vendor)) ASC, min(lower(product_title)) ASC",
      "available" => "sum(coalesce(available, 0)) DESC, min(lower(product_title)) ASC"
    }.freeze
    SORT_WORDS = { "title" => "Title", "vendor" => "Vendor", "available" => "Available, most first" }.freeze
    # The order of the tab "Needs clarification" unless another is chosen, and of no
    # other tab (#165): products with units on offer before the others, and
    # within each, those whose picture a listing beside them shows first,
    # since a look decides them; then by title.
    PICTURE_ORDER = "pictures".freeze
    PICTURE_ORDER_WORDS = "On offer, same picture first".freeze
    # The filters a chip shows and removes, in their order. The tab has none.
    FILTERS = %w[q vendor status offer why hint found review].freeze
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
      include OptionValues

      def continues? = policy == "CONTINUE"
      # What is on hand and neither available nor committed (damaged, set aside, …); nil where the location does not stock the variant.
      def unavailable = (on_hand - available - committed if stocked)
    end
    VARIANT_COLUMNS = %i[shopify_product_id shopify_variant_id handle product_title position sku options inventory_policy tracked stocked available on_hand committed].freeze

    attr_reader :reading, :tab, :q, :vendor, :status, :offer, :why, :hint, :found, :review, :sort

    # wait: how long another comparison may take that is worked out just then. A job has more time than a page.
    def initialize(params, reading: ShopInventoryReading.current, wait: Admin::InventoryTurn::WAIT)
      @wait = wait
      params = params.to_h.transform_keys(&:to_s)
      @reading = reading
      @q, @vendor = %w[q vendor].map { |name| text(params[name]) }
      @tab = known(params["tab"], TAB_WORDS.keys)
      @status = known(params["status"], statuses)
      @offer = known(params["offer"], OFFER_WORDS.keys)
      @why = known(params["why"], WHY_WORDS.keys)
      @hint = known(params["hint"], HINT_WORDS.keys)
      @found = known(params["found"], FOUND_WORDS.keys)
      @review = known(params["review"], REVIEW_WORDS.keys)
      @sort = known(params["sort"], sort_words.keys) || default_sort
    end

    # { an order this tab offers => its words }
    def sort_words = by_pictures? ? { PICTURE_ORDER => PICTURE_ORDER_WORDS, **SORT_WORDS } : SORT_WORDS

    # The statuses the reading's products have, as the shop names them.
    def statuses = @statuses ||= items.distinct.order(:product_status).pluck(:product_status)

    # { tab => the number of products a click on it lists }, within every
    # other filter that is set.
    def tab_counts = @tab_counts ||= TAB_WORDS.keys.index_with { |name| count(tabbed(filtered, name)) }

    # What "All" lists within the filters.
    def total = @total ||= count(filtered)

    # The number of products the tab and the filters leave.
    def size = @tab ? tab_counts.fetch(@tab) : total

    # Of these, the ones with a unit customers can buy.
    def size_on_offer = @size_on_offer ||= count(tabbed(filtered, @tab).where(shopify_product_id: products_with(items.where("available > 0"))))

    # The products of one page, and what the page links say.
    def page(number)
      page = Page.of(number, total: size, per_page: PER_PAGE)
      @pagination = page.to_h
      groups(@sort == PICTURE_ORDER ? ids_by_pictures(page.offset) : ordered(tabbed(filtered, @tab), @sort).limit(PER_PAGE).offset(page.offset).pluck(:shopify_product_id))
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
    # OlderProducts::Classes with the catalogue as it stands. One at a time in
    # a process (Admin::InventoryTurn): it may raise Busy.
    def comparison
      @comparison ||= Admin::InventoryTurn.fetch(@reading&.id, wait: @wait) { OlderProducts::Classes.new(shop_products, catalogue: OlderProducts::Catalogue.of_shop) }
    end

    # What the pictures say about these products and the cards beside them
    # (OlderProducts::Pictures; #165). It gives no product a class.
    def pictures(groups) = (@pictures if @pictures && groups.all? { |group| @pictured.include?(group.product_id) }) || pictures_of(groups.map(&:product_id))

    # The compared products in the order their pictures are read
    # (ShopPicturesJob): those that are not clear first, and of these and of
    # the others those with units on offer first.
    def compared_in_order
      on_offer = products_on_offer
      comparison.verdicts.sort_by { |id, verdict| [ verdict.klass == "not_clear" ? 0 : 1, on_offer.include?(id) ? 0 : 1, id ] }.map(&:first)
    end

    # The IDs of the cards beside the products that are not clear, in the
    # same order: whose pictures are read first (Synchronization::CardPictures).
    def cards_in_question
      unclear = comparison.ids("not_clear").to_set
      compared_in_order.select { |id| unclear.include?(id) }.flat_map { |id| comparison[id].candidates.map(&:external_id) }.uniq
    end

    # { a way of FOUND_WORDS => how many products are "still listed" by it }, whatever the filters.
    def found_counts = @found_counts ||= FOUND_REASONS.transform_values { |reason| comparison.ids_for(reason).size }

    # { a hint => the products it is given beside }, whatever the filters (HINT_WORDS).
    def hinted = @hinted ||= { "others" => comparison.ids_of_others_cards, "model" => comparison.ids_of_others_by_model }

    # { a product's ID => the places of its pictures the content review held back (HeldBackPicture) }, whatever the filters.
    def held_back = @held_back ||= HeldBackPicture.in_the_shop.then { |held| held.any? ? held.slice(*items.where(shopify_product_id: held.keys).distinct.pluck(:shopify_product_id)) : held }

    # What a model can be asked about these products (#165), in the order it is asked.
    def model_questions = @model_questions ||= OlderProducts::ModelQuestions.new(comparison, ids: compared_in_order, on_offer: products_on_offer)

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

    # { vendor => OlderProducts::Vendor }: the vendors of the compared
    # products, and those a word stands for, whatever the filters. For the
    # vendors' page (Admin::InventoryVendorList).
    def vendors
      @vendors ||= begin
        compared = comparison.verdicts.values.group_by { |verdict| verdict.product.vendor }
        said = VendorDecision.current
        units = items.group(:shopify_product_id).sum("GREATEST(COALESCE(available, 0), 0)")
        (compared.keys | said.reject { |_, decision| decision.taken_back? }.keys).index_with do |name|
          OlderProducts::Vendor.new(name, verdicts: compared.fetch(name, []), units: units, classes: comparison, decision: said[name])
        end
      end
    end

    # The filters that are set, without the tab, in the order of FILTERS.
    def active = FILTERS.filter_map { |name| [ name, public_send(name) ] if public_send(name) }.to_h

    def filtered? = @tab.present? || active.any?

    # The list's address as the values it took leave it: what a tab, a chip
    # and a page link start from. The order only where it is not the default.
    def query = active.merge("tab" => @tab, "sort" => (@sort unless @sort == default_sort)).compact

    private

    def by_pictures? = @tab == "not_clear"
    def default_sort = by_pictures? ? PICTURE_ORDER : "title"

    def ordered(scope, sort) = scope.group(:shopify_product_id).order(Arel.sql(SORTS.fetch(sort)), :shopify_product_id)
    def products_on_offer = items.where("available > 0").distinct.pluck(:shopify_product_id).to_set

    # The products of the page that starts at this place, in the order
    # PICTURE_ORDER. The pictures are compared for the products with units on
    # offer, for those without, or for both: for whichever the page shows.
    def ids_by_pictures(offset)
      on_offer = products_on_offer
      page = offset...(offset + PER_PAGE)
      start = 0
      parts = ordered(tabbed(filtered, @tab), "title").pluck(:shopify_product_id).partition { |id| on_offer.include?(id) }.map do |ids|
        places = start...(start += ids.size)
        [ ids, places.any? && places.overlap?(page) ]
      end
      pictures = pictures_of(parts.select(&:last).flat_map(&:first))
      parts.flat_map { |ids, shown| shown ? ids.partition { |id| pictures.found?(id) }.flatten : ids }.slice(page) || []
    end

    def pictures_of(ids)
      @pictured = ids.to_set
      @pictures = OlderProducts::Pictures.new(ids.index_with { |id| comparison[id]&.shown_cards.to_a })
    end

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
      scope = scope.where(shopify_product_id: hinted.fetch(@hint)) if @hint
      scope = scope.where(shopify_product_id: comparison.ids_for(FOUND_REASONS.fetch(@found))) if @found
      scope = scope.where(shopify_product_id: held_back.keys) if @review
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
