module Admin
  # The list of Shop import (/admin/imports) as its filters leave it: the
  # rows, the numbers on its status tabs and the filters that are set, from
  # one object, so that no filter is counted a second way. It reads the
  # database alone. A value it does not know is ignored, and so is an array
  # or a hash: only a String counts, as Admin::BaseController#text_param
  # reads it.
  #
  #   list = Admin::ImportList.new(request.query_parameters)
  #   list.scope          # the rows, newest change first
  #   list.state_counts   # { "ready" => 3, … } under every other filter that is set
  #   list.active         # { "q" => "reze", "hold" => "paused" }: what a chip shows
  class ImportList
    # The filters a chip shows and removes, in their order. The state is the
    # tabs' and has no chip.
    FILTERS = %w[q hold successor shop draft stock activation letters].freeze
    SUCCESSORS = %w[proposed].freeze
    # The letters of a product of the shop its description there does not
    # explain (#117; Admin::UnexplainedLetters).
    LETTERS_WORDS = { "unexplained" => "Letters not explained in the shop" }.freeze
    # What the list can be narrowed to by the shop: the link and the latest
    # dry run (ShopLinks), and what a row says "Planned" or "Ready, waits for
    # you" of (ShopOutlook).
    SHOP = (ShopLinks::FILTERS + ShopOutlook::FILTERS).freeze
    # "In the shop" values the supplier catalog takes too (Admin::CatalogList).
    COMPATIBLE_SHOP = (%w[yes gone no] + ShopOutlook::FILTERS).freeze

    # The words of the tabs, the selects and the chips, by value.
    STATE_WORDS = { "new" => "Taken in", "waiting" => "Waiting", "failed" => "Failed", "review" => "Review", "ready" => "Ready", "excluded" => "Excluded" }.freeze
    HOLD_WORDS = { "paused" => "Paused", "excluded" => "Excluded by a person", "joined" => "Joined into a product of the shop", "stock_only" => "Taken in for the stock only" }.freeze
    SHOP_WORDS = {
      "yes" => "In the shop", "created" => "Created by the app", "existing" => "In the shop before the app", "open" => "In the shop, something open", "gone" => "No longer in the shop",
      "no" => "Not in the shop", "planned" => "Not in the shop: planned", "waits" => "Not in the shop: ready, waits for you", "would_create" => "Dry run: would create", "would_complete" => "Dry run: would add what is missing",
      "dry_run_blocked" => "Dry run: something in the way", "nothing_to_send" => "Dry run: nothing to send"
    }.freeze

    # Why a product that failed or waits does: the first step that failed,
    # else the first that is blocked, in the order of the pipeline.
    StepNote = Data.define(:step, :status, :blocked_reason) do
      def failed? = status == "failed"
    end

    attr_reader :q, :state, :hold, :shop, :successor, :draft, :stock, :activation, :letters

    def initialize(params)
      params = params.to_h.transform_keys(&:to_s)
      query = params["q"]
      @q = query.strip.presence if query.is_a?(String)
      @state = known(params["state"], PreparedProduct::STATES)
      @hold = known(params["hold"], PreparedProduct::HOLDS)
      @shop = known(params["shop"], SHOP)
      @successor = known(params["successor"], SUCCESSORS)
      # What the scheduled run would create, keep of the stock or activate,
      # or why a product waits: the page of the scheduled runs links here.
      @draft = known(params["draft"], Imports::Automation::DraftCheck.filters)
      @stock = known(params["stock"], Imports::Automation::MaintenanceCheck.filters)
      @activation = known(params["activation"], Imports::Automation::ActivationCheck.filters)
      @letters = known(params["letters"], LETTERS_WORDS.keys)
    end

    # The prepared products the filters leave, newest change first.
    def scope = ordered.includes(:franchise, :sources, *(:shop_product if everything?), variants: :supplier_variant)

    # The first of them, with what a link to each needs and no more: the
    # names beside a reason on the dashboard (Admin::AttentionNames).
    def first(count) = ordered.includes(:sources).limit(count).to_a

    # { state => count } of what every other filter that is set leaves: the
    # number on a tab is what a click on it lists (owner, decision W). "Review"
    # leaves out what is active in the shop (PreparedProduct.on_tab, #180);
    # "All" and its number have it.
    # Without a filter these are Admin::ShopNumbers#states. One query.
    def state_counts = tabs.counts

    def total = tabs.total

    # { hold => count } of every prepared product, as the select of the hold
    # shows them.
    def hold_counts = @hold_counts ||= PreparedProduct.where.not(hold: nil).group(:hold).count

    # The filters that are set, without the state, in the order of FILTERS:
    # { "q" => "reze", "hold" => "paused" }.
    def active = FILTERS.filter_map { |name| [ name, public_send(name) ] if public_send(name) }.to_h

    # What the supplier catalog takes over when the list is switched
    # (owner, decision X): the search, and "in the shop" where it is a value
    # both lists know.
    def compatible = { "q" => @q, "shop" => (@shop if COMPATIBLE_SHOP.include?(@shop)) }.compact

    # What a row says of a product that is not in the shop, from the object
    # the filter asks too.
    def outlook = @outlook ||= ShopOutlook.new

    def filtered? = @state.present? || active.any?

    # The list's address as the values it took leave it: what a tab, a chip
    # and a page link start from, so that none carries a value the list
    # ignored.
    def query = active.merge("state" => @state).compact

    # { prepared product ID => StepNote } of the products of a page that
    # have a step that failed or is blocked. One query.
    def step_notes(ids)
      return {} if ids.empty?

      order = Imports::Pipeline::STEP_NAMES
      ImportStep.where(prepared_product_id: ids, status: %w[failed blocked]).order(:id)
                .pluck(:prepared_product_id, :name, :status, :blocked_reason)
                .group_by(&:first).transform_values do |steps|
                  first = steps.min_by { |_, name, status, _| [ status == "failed" ? 0 : 1, order.index(name) || order.size ] }
                  StepNote.new(step: first[1], status: first[2], blocked_reason: first[3])
                end
    end

    private

    def tabs = @tabs ||= conditions(listed).tabs

    # A product taken in for its stock alone (#51; docs/SHOPIFY.md, "Taken in
    # for the stock") is not prepared, and would stand among the products
    # that wait for it. The list has it where it is asked for: by its hold,
    # by what the scheduled run keeps of the stock, or by the proposals of a
    # successor listing, which it may be a side of (#170) and which wait for a
    # person (Admin::ShopNumbers#successors_proposed counts them too).
    def everything? = @hold == "stock_only" || @stock.present? || @successor.present?
    def listed = everything? ? PreparedProduct.all : PreparedProduct.prepared_for_shop

    def ordered
      conditions(listed).then { |scope| @state ? scope.on_tab(@state) : scope }.order(updated_at: :desc, id: :desc)
    end

    def known(value, values) = (value if value.is_a?(String) && values.include?(value))

    # Every filter but the state. The checks of the scheduled run are asked
    # once a request: the rows and the counts take the same IDs.
    def conditions(scope)
      scope = scope.where(hold: @hold) if @hold
      scope = (ShopOutlook::FILTERS.include?(@shop) ? outlook : ShopLinks).prepared(scope, @shop) if @shop
      scope = scope.successor_proposed if @successor
      scope = scope.where(id: draft_ids) if @draft
      scope = scope.where(id: stock_ids) if @stock
      scope = scope.where(id: activation_ids) if @activation
      scope = scope.where(id: unexplained_ids) if @letters
      return scope unless @q

      pattern = "%#{PreparedProduct.sanitize_sql_like(@q)}%"
      scope.where(
        "prepared_products.title ILIKE :q OR prepared_products.character ILIKE :q OR prepared_products.import_key ILIKE :q " \
        "OR EXISTS (SELECT 1 FROM prepared_variants pv WHERE pv.prepared_product_id = prepared_products.id AND pv.sku ILIKE :q)", q: pattern
      )
    end

    def draft_ids = @draft_ids ||= Imports::Automation::DraftCheck.new.ids_with(@draft)
    def stock_ids = @stock_ids ||= Imports::Automation::MaintenanceCheck.new.ids_with(@stock)
    def unexplained_ids = @unexplained_ids ||= UnexplainedLetters.ids
    def activation_ids = @activation_ids ||= Imports::Automation::ActivationCheck.new.ids_with(@activation)
  end
end
