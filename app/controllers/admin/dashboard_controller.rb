module Admin
  # The dashboard: what the database knows, through its readers. It holds
  # no count of its own: a number has one reader, which the list it links
  # to shares (CatalogNumbers, ShopNumbers, AutomationNumbers, StatusLine,
  # Ai::Budget, Imports::Automation::Mode and MaintenanceCheck; the names
  # beside a reason are AttentionNames'). Nothing here asks a model, the
  # shop, Seal or the supplier, and nothing is written.
  class DashboardController < BaseController
    # The periods of the cost chart; any other value of `days` is the first.
    PERIODS = Ai::Budget::PERIODS
    # How many rows the tiles "On offer, though the supplier no longer delivers" and "Latest products" show.
    ON_OFFER = 5
    LATEST = 5

    def show
      @days = PERIODS.find { |days| days.to_s == params[:days] } || PERIODS.first
      budget = Ai::Budget.new
      @summary = budget.summary
      @daily = budget.daily(@days)
      @ai_blocker = Imports::Pipeline.ai_blocker
      # The switch 7D · 30D asks for the card alone (a Turbo frame).
      return render(partial: "ai", locals: { summary: @summary, daily: @daily, days: @days, blocker: @ai_blocker }) if turbo_frame_request_id == "ai-usage"

      @catalog = CatalogNumbers.new
      @shop = ShopNumbers.new
      @status = StatusLine.new(numbers: @shop)
      @mode = Imports::Automation::Mode.current
      @automation = AutomationNumbers.new
      @names = AttentionNames.new(shop: @shop)
      @stock_check = Imports::Automation::MaintenanceCheck.new
      @on_offer = @stock_check.to_zero
      @on_offer_products = PreparedProduct.where(id: @on_offer.first(ON_OFFER).map(&:prepared_id)).includes(:sources).index_by(&:id)
      @suppliers = Supplier.order(:name).to_a
      @last_failure = SyncRun.unsuccessful.recent.includes(:supplier).first
      @recent_runs = SyncRun.recent.includes(:supplier).limit(3)
      @recent_products = Product.published.includes(:supplier, :variants).order(published_at: :desc, id: :desc).limit(LATEST).to_a
      # Which of them are prepared, so that each links to the tab of its page that has its work (owner, decision AC),
      # and how the prepared ones stand.
      @shop_links = ShopLinks.for(@recent_products)
      @states = PreparedProduct.where(id: @shop_links.values.filter_map(&:prepared_product_id)).pluck(:id, :state).to_h
    end
  end
end
