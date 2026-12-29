module Admin
  # The list of the supplier catalog (/admin/products) as its filters and
  # its sort order leave it: the rows, the numbers on its tabs and
  # the filters that are set, from one object, so that no filter is counted
  # a second way. It reads the database alone. A value it does not know is
  # ignored, and so is an array or a hash: only a String counts.
  class CatalogList
    # The sort orders the list offers, each by its parameter; the first is
    # the default. "First picture" is the listing's place in the supplier's
    # time: without a first picture, it is placed by its first sight.
    SORTS = {
      "first_picture" => Product::SUPPLIER_TIME,
      "first_seen" => "products.first_seen_at",
      "title" => "lower(products.original_title)",
      "studio" => "lower(products.studio)",
      "franchise" => "lower(products.franchise)",
      "price" => "products.min_full_price",
      "variants" => "variants_count",
      "availability" => "products.availability",
      "images" => "images_count",
      "status" => "products.extraction_status"
    }.freeze
    DEFAULT_SORT = "first_picture".freeze
    FLAGS = %w[needs_review missing_images unknown_price delisted old_at_first_sight].freeze
    # Where a listing stands in the shop: "yes" and "no", or one state of a row's column "Shop" (ShopStates).
    SHOP = (%w[yes no] + ShopStates::ALL).freeze
    # The states that have a tab, in their order (#171). "No longer in the
    # shop" has one only while there is such a listing (#tabs). The rarer
    # states are under "More filters", as "yes" and "no" are.
    TABS = %w[active draft planned waits review failed excluded not_prepared].freeze
    # The filters a chip shows and removes, in their order; the shop only
    # where no tab shows it (#active). status is the extraction.
    FILTERS = %w[q supplier availability studio franchise days flag status shop].freeze

    # The words of the tabs, the selects and the chips, by value.
    STATUS_WORDS = { "complete" => "Complete", "partial" => "Partial", "pending" => "Pending", "failed" => "Failed" }.freeze
    # What a row says under "Attention" of a listing whose page was not read completely, with the badge's tone. "complete" says nothing (#171).
    EXTRACTION_FLAGS = { "partial" => [ "extraction partial", :warn ], "pending" => [ "details not read yet", :info ], "failed" => [ "extraction failed", :bad ] }.freeze
    SORT_WORDS = {
      "first_picture" => "First picture", "first_seen" => "First discovered", "title" => "Title", "studio" => "Studio", "franchise" => "Franchise", "price" => "Full price",
      "variants" => "Variants", "availability" => "Availability", "images" => "Images", "status" => "Extraction"
    }.freeze
    DAYS_WORDS = { "today" => "Today", "7" => "Last 7 days", "30" => "Last 30 days" }.freeze
    # The longest period an address may ask for: ten years. A larger number is this one, so that the date the query
    # counts from stays a date PostgreSQL takes (days=99999999999999999999 gave a 500).
    MAX_DAYS = 3650
    # The words of the column "Shop", those of the more frequent states first.
    SHOP_WORDS = {
      "yes" => "In the shop", "no" => "Not in the shop",
      "active" => "Active", "draft" => "Draft", "planned" => "Planned", "waits" => "Ready, waits for you", "review" => "In review", "failed" => "Failed", "excluded" => "Excluded",
      "not_prepared" => "Not prepared", "gone" => "No longer in the shop", "preparing" => "In preparation", "paused" => "Paused", "joined" => "Joined", "archived" => "Archived", "unlisted" => "Unlisted",
      "unread" => "In shop, status not read", "none" => "Not in shop, for its stock only"
    }.freeze
    # "Older when first seen": Product::OLD_AT_FIRST_SIGHT, what the scheduled run leaves to a person (#114).
    FLAG_WORDS = { "needs_review" => "Needs review", "missing_images" => "Missing images", "unknown_price" => "Unknown full price", "delisted" => "Delisted", "old_at_first_sight" => "Older when first seen" }.freeze

    attr_reader :q, :supplier, :status, :availability, :studio, :franchise, :days, :flag, :shop, :sort, :direction

    # now: the time "today" and "the last N days" count from. "Today" is
    # the UTC day, the boundary Admin::CatalogNumbers#new_today counts by
    # (owner, decision J).
    def initialize(params, now: Time.current)
      params = params.to_h.transform_keys(&:to_s)
      @now = now
      @q, @supplier, @studio, @franchise = %w[q supplier studio franchise].map { |name| text(params[name]) }
      days = text(params["days"])
      @days = days == "today" ? days : ([ days.to_i, MAX_DAYS ].min.to_s if days.to_i.positive?)
      @status = known(params["status"], Product::EXTRACTION_STATUSES)
      @availability = known(params["availability"], Product::AVAILABILITIES)
      @flag = known(params["flag"], FLAGS)
      @shop = known(text(params["shop"]), SHOP)
      @sort = known(params["sort"], SORTS.keys) || DEFAULT_SORT
      @direction = params["direction"] == "asc" ? "asc" : "desc"
    end

    # The listings the filters leave, in the sort order, unknown values
    # last in both directions; with the number of their images and their
    # variants.
    def scope
      with_counts.includes(:supplier).order(ordering, id: :desc)
    end

    # The first of them, without what only a row of the list shows: the
    # names beside a reason on the dashboard (Admin::AttentionNames).
    def first(count) = with_counts.order(ordering, id: :desc).limit(count).to_a

    # { state in the shop => count } of what every other filter that is set
    # leaves: the number on a tab is what a click on it lists (owner,
    # decision W). One query, whatever the number of listings, and the walk
    # over the ready products (#outlook).
    def shop_counts = @shop_counts ||= states.counts(conditions(Product.all))

    def total = shop_counts.values.sum

    # { state => words } of the tabs, in their order.
    def tabs = SHOP_WORDS.slice(*TABS, *(ShopStates::GONE if @shop == ShopStates::GONE || shop_counts.key?(ShopStates::GONE)))

    # The filters that are set, in the order of FILTERS, without the shop
    # where a tab shows it: { "q" => "messmer", "flag" => "delisted" }.
    def active = FILTERS.filter_map { |name| [ name, public_send(name) ] if public_send(name) && !(name == "shop" && tab?) }.to_h

    # What Shop import takes over when the list is switched (owner,
    # decision X): the search, and the shop where it is a value both lists
    # know.
    def compatible = { "q" => @q, "shop" => (@shop if ImportList::COMPATIBLE_SHOP.include?(@shop)) }.compact

    # What a row says of a prepared product that is not in the shop, from
    # the object the filter asks too.
    def outlook = @outlook ||= ShopOutlook.new(now: @now)

    # The words of the period on its chip: "Today", "Last 7 days", and for a number the select does not offer "Last
    # day" or "Last 90 days".
    def days_words
      return unless @days

      DAYS_WORDS.fetch(@days) { @days == "1" ? "Last day" : "Last #{@days} days" }
    end

    def filtered? = @shop.present? || active.any?

    # The list's address as the values it took leave it: what a tab, a chip,
    # a sort link and a page link start from, so that none carries a value
    # the list ignored. The order only where it is not the default.
    def query
      order = { "sort" => @sort, "direction" => @direction } unless @sort == DEFAULT_SORT && @direction == "desc"
      active.merge("shop" => @shop).merge(order || {}).compact
    end

    # The listings of a page that the filters "Missing images" and "Unknown
    # full price" would list: their badges in the column "Attention", by
    # the same scopes. Two queries.
    def attention(ids)
      return { "missing_images" => Set.new, "unknown_price" => Set.new } if ids.empty?

      {
        "missing_images" => Product.without_images.where(id: ids).pluck(:id).to_set,
        "unknown_price" => Product.with_unknown_full_price.where(id: ids).pluck(:id).to_set
      }
    end

    private

    # The two counts are columns the list can be sorted by.
    def with_counts
      conditions(Product.all).then { |scope| @shop ? in_shop(scope) : scope }
                             .select(
                               "products.*",
                               "(SELECT COUNT(*) FROM product_images pi WHERE pi.product_id = products.id) AS images_count",
                               "(SELECT COUNT(*) FROM product_variants pv WHERE pv.product_id = products.id) AS variants_count"
                             )
    end

    # Unknown values last in both directions, as the index of the default
    # order has them.
    def ordering
      by = Arel.sql(SORTS.fetch(@sort))
      (@direction == "asc" ? by.asc : by.desc).nulls_last
    end

    def text(value) = (value.strip.presence if value.is_a?(String))
    def known(value, values) = (value if value.is_a?(String) && values.include?(value))

    def tab? = TABS.include?(@shop) || @shop == ShopStates::GONE

    def states = @states ||= ShopStates.new(planned: -> { outlook.planned_ids(rows: ShopOutlook::FILTERS.include?(@shop)) })

    # "No" leaves out what the shop no longer has: it was there, and has a tab of its own.
    def in_shop(scope)
      case @shop
      when "yes" then states.products(scope, *ShopStates::IN_SHOP)
      when "no" then states.products(scope, *ShopStates::NOT_IN_SHOP)
      else states.products(scope, @shop)
      end
    end

    # Every filter but the shop.
    def conditions(scope)
      scope = scope.search(@q) if @q
      scope = scope.for_supplier_slug(@supplier) if @supplier
      scope = scope.where(availability: @availability) if @availability
      scope = scope.where("products.studio ILIKE ?", "%#{Product.sanitize_sql_like(@studio)}%") if @studio
      scope = scope.where("products.franchise ILIKE ?", "%#{Product.sanitize_sql_like(@franchise)}%") if @franchise
      scope = scope.new_at_supplier_since(@days.to_i.days.ago(@now)) if @days.to_i.positive?
      scope = scope.new_at_supplier_since(@now.beginning_of_day) if @days == "today"
      scope = scope.where(extraction_status: @status) if @status

      case @flag
      when "needs_review" then scope.needing_review
      when "missing_images" then scope.without_images
      when "unknown_price" then scope.with_unknown_full_price
      when "delisted" then scope.where.not(delisted_at: nil)
      when "old_at_first_sight" then scope.old_at_first_sight
      else scope
      end
    end
  end
end
