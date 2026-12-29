module Admin
  # Whether a supplier's listing is in the shop, for the lists of the admin
  # interface: the prepared product it belongs to has a link to a product of
  # the shop (shop_products), whatever its latest push left open. The status
  # is the one a push last read, as the section "Shop" shows it
  # (Shopify::Overview); nothing here asks the shop. A product the latest push
  # that looked did not find is no longer in the shop (#171), and an excluded
  # one then rests as excluded. Product learns nothing
  # about the import layer: a list reads this for its page.
  module ShopLinks
    # The prepared product a listing belongs to: the first that has it as a
    # source, as Imports::Intake.linked finds it.
    PREPARED = "(SELECT MIN(prepared_product_sources.prepared_product_id) FROM prepared_product_sources " \
               "WHERE prepared_product_sources.product_id = products.id)".freeze
    # The import excluded that prepared product: by its state, or a person's hold (as a row of Shop import counts it,
    # PreparedProduct#excluded? or #ruled_out?). Read with the link, in the same query: a list then shows the listing's
    # picture small only (admin/shared/_thumbnail, large: false).
    EXCLUDED = "COALESCE(prepared_products.state = 'excluded' OR prepared_products.hold = 'excluded', false)".freeze
    # What an Entry has of the prepared product and its link, read in that one query, in the order of #entries.
    READ = [
      Arel.sql("shop_products.origin"), Arel.sql("shop_products.shopify_product_id"), Arel.sql(EXCLUDED), Arel.sql("prepared_products.state"),
      Arel.sql("prepared_products.hold"), Arel.sql("prepared_products.exclusion_reasons -> 0 ->> 'code'")
    ].freeze

    # What the latest dry run of a prepared product says a push would do, as
    # the scheduled run counts its dry runs (Imports::Automation::DryRuns):
    # create the product, complete it, nothing because something stands in
    # the way, or nothing because the shop has everything. It is the latest
    # push of the product, a person's or the schedule's, when that is a dry
    # run of a push: a write after it, or a dry run of an activation or a
    # maintenance run, leaves the product out.
    DRY_RUNS = %w[would_create would_complete dry_run_blocked nothing_to_send].freeze
    PUSHES = %w[create complete].freeze
    # A dry run with a step that would send something (Shopify::Preview.sends?).
    SENDS = "shop_pushes.steps @> '[{\"status\": \"planned\"}]'".freeze

    # What a list of prepared products can be narrowed to: in the shop, by
    # how it got there, in the shop with something open, no longer in the
    # shop, or not in the shop; or by what its latest dry run says (DRY_RUNS).
    # Every prepared product is one of "yes", "gone" and "no".
    FILTERS = (%w[yes created existing open gone no] + DRY_RUNS).freeze
    # A latest push with one of these left something open: it wrote and the
    # product still lacks something, something stood in the way, or a step
    # was refused or broke.
    OPEN = %w[incomplete blocked failed].freeze

    # What a list shows about a listing. Without a prepared product it has
    # no link either; status (ACTIVE, DRAFT, …) and read_at are nil while no
    # push has read the shop's product it is linked to. missing: the latest
    # push that looked did not find it there (ShopPush#missing?), at read_at. excluded: the import
    # excluded the prepared product (EXCLUDED); false without one. state,
    # hold: where the prepared product stands; exclusion: the code of the
    # first reason it is excluded for. nil without one. What a list says of a
    # product that is not in the shop follows from them (ShopOutlook).
    Entry = Data.define(:prepared_product_id, :origin, :shopify_product_id, :status, :read_at, :excluded, :state, :hold, :exclusion, :missing) do
      def initialize(missing: false, excluded: false, state: nil, hold: nil, exclusion: nil, **rest) = super(missing: missing, excluded: excluded == true, state: state, hold: hold, exclusion: exclusion, **rest)

      def excluded? = excluded
      def prepared? = !prepared_product_id.nil?
      def linked? = !shopify_product_id.nil?
      def in_shop? = linked? && !missing
      # The shop had it and no longer has it. Once a person excluded it, it is
      # an excluded product like any other.
      def gone? = linked? && missing && !excluded?
      def created? = origin == "created"
    end

    module_function

    # The prepared products of a scope a filter leaves (FILTERS). "open":
    # in the shop, and the latest push, a dry run or a write, left
    # something open (OPEN).
    def prepared(scope, filter)
      linked = ShopProduct.not_missing.select(:prepared_product_id)
      gone = PreparedProduct.where(id: ShopProduct.missing.select(:prepared_product_id)).where("NOT #{EXCLUDED}").select(:id)
      case filter
      when "yes" then scope.where(id: linked)
      when "created", "existing" then scope.where(id: linked.where(origin: filter))
      when "open" then scope.where(id: ShopPush.latest_of(ShopPush.where(prepared_product_id: linked)).where(status: OPEN).select(:prepared_product_id))
      when "gone" then scope.where(id: gone)
      when "no" then scope.where.not(id: linked).where.not(id: gone)
      when *DRY_RUNS then scope.where(id: dry_runs(filter).select(:prepared_product_id))
      else raise ArgumentError, "unknown filter #{filter.inspect}"
      end
    end

    # { filter => count } of DRY_RUNS for the prepared products of a scope.
    def dry_run_counts(scope) = DRY_RUNS.index_with { |filter| prepared(scope, filter).count }

    # { prepared product ID => filter } of DRY_RUNS for the prepared
    # products of a list: what the latest dry run of each says, by the same
    # filters. A product whose latest push is no dry run of a push is not in
    # it. One query per filter, whatever the length of the list.
    def dry_run_verdicts(prepared_ids)
      return {} if prepared_ids.empty?

      DRY_RUNS.each_with_object({}) do |filter, verdicts|
        dry_runs(filter).where(prepared_product_id: prepared_ids).pluck(:prepared_product_id).each { |id| verdicts[id] = filter }
      end
    end

    # The latest pushes of the products that are dry runs saying this.
    def dry_runs(filter)
      latest = ShopPush.latest_of(ShopPush.all).where(dry_run: true)
      case filter
      when "would_create" then latest.where(status: "planned", action: "create").where(SENDS)
      when "would_complete" then latest.where(status: "planned", action: "complete").where(SENDS)
      when "nothing_to_send" then latest.where(status: "planned", action: PUSHES).where.not(SENDS)
      # Blocked before the plan was built (the shop could not be read, the product was busy) counts too.
      when "dry_run_blocked" then latest.where(status: "blocked", action: [ nil, *PUSHES ])
      else raise ArgumentError, "unknown filter #{filter.inspect}"
      end
    end

    # { prepared product ID => Entry } for the prepared products of a page,
    # by the rules of #for: the link, the status the latest push that read
    # the linked product found, and how the import has it. Two queries,
    # whatever its length.
    def for_prepared(prepared_ids)
      return {} if prepared_ids.empty?

      rows = PreparedProduct.where(id: prepared_ids).left_joins(:shop_product).pluck(:id, *READ).to_h { |id, *link| [ id, link ] }
      entries(prepared_ids.to_h { |id| [ id, [ id, *rows[id] ] ] })
    end

    # The IDs of the prepared products of a page whose latest push left
    # something open, by the filter "open" itself. One query.
    def open_among(prepared_ids)
      return Set.new if prepared_ids.empty?

      prepared(PreparedProduct.where(id: prepared_ids), "open").pluck(:id).to_set
    end

    # { product ID => Entry } for the listings of a page: two queries,
    # whatever its length, with how the import has a listing's prepared
    # product.
    def for(products)
      ids = products.map(&:id)
      return {} if ids.empty?

      rows = Product.where(id: ids).joins("LEFT JOIN shop_products ON shop_products.prepared_product_id = #{PREPARED}")
                    .joins("LEFT JOIN prepared_products ON prepared_products.id = #{PREPARED}")
                    .pluck(:id, Arel.sql(PREPARED), *READ)
                    .to_h { |id, *link| [ id, link ] }
      entries(ids.to_h { |id| [ id, rows[id] ] })
    end

    # { key => Entry } of { key => [ prepared product ID, what READ names ] }:
    # the status is the one the latest push that read the linked product
    # found. One query.
    def entries(links)
      states = ShopPush.latest_states(links.values.filter_map { |prepared, _, shop_id| prepared if shop_id })
      links.transform_values do |prepared, origin, shop_id, excluded, stage, hold, exclusion|
        state = states[prepared] if shop_id
        status = state&.status_of(shop_id)
        missing = state&.missing?(shop_id) == true
        Entry.new(prepared_product_id: prepared, origin: origin, shopify_product_id: shop_id, status: status, read_at: (state.read_at if status || missing), missing: missing, excluded: excluded,
                  state: stage, hold: hold, exclusion: exclusion)
      end
    end
  end
end
