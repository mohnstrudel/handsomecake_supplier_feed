module Admin
  # The page "Shop inventory" (#51; docs/SHOPIFY.md, "The shop's
  # inventory"): every product of the shop with its variants and their
  # numbers at the stock location, as a reading a person started found them.
  #
  # The page reads the database only (Admin::InventoryList). Its one action
  # asks for a reading: a row of shop_inventory_readings and ShopInventoryJob,
  # which reads the shop by queries with a client built to read. Nothing
  # here writes to the shop, makes a decision, links a product, records
  # stock or starts a run, and no request of the page asks the shop.
  class ShopInventoryController < BaseController
    NOT_CONFIGURED = ShopInventoryJob::NOT_CONFIGURED
    UNDER_WAY = "A reading is under way already. The page shows it once it is done.".freeze
    ASKED = "Reading the shop's inventory… Nothing is written to the shop. The page shows it once the job is done.".freeze

    def show
      @list = InventoryList.new(request.query_parameters)
      @groups = @list.page(text_param(:page))
      @pagination = @list.pagination
      @open = ShopInventoryReading.open
      @failure = ShopInventoryReading.last_failure
      @configured = FeedSettings.shopify_configured?
      @pictures = InventoryPictures.new(@list.comparison) if @list.reading
      @model_run = ModelComparisonRun.latest
      @after_hint = OlderProductDecision.after_hint
    end

    def create
      return redirect_to(admin_shop_inventory_path, alert: NOT_CONFIGURED) unless FeedSettings.shopify_configured?

      reading = ShopInventoryReading.request!(by: current_admin.email)
      return redirect_to(admin_shop_inventory_path, alert: UNDER_WAY) unless reading

      ShopInventoryJob.perform_later(reading.id)
      redirect_to admin_shop_inventory_path, notice: ASKED
    end
  end
end
