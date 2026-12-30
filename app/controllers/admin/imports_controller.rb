module Admin
  # Where the preparation of products stands: how many wait for what, what
  # the model work cost, and the list of prepared products.
  class ImportsController < BaseController
    def index
      # The list's filters in one object: the rows, the tabs' numbers and the chips (Admin::ImportList).
      @list = ImportList.new(request.query_parameters)
      @prepared = paginate(@list.scope)
      ids = @prepared.map(&:id)
      # A joined product has no listing of its own: its row leads to the product it went into.
      @joined_into = SuccessorCandidate.where(status: "joined", successor_id: @prepared.select(&:joined?).map(&:id))
                                       .includes(prepared_product: [ :sources, :shop_product ]).index_by(&:successor_id)
      # The small image of each listed product: an image that is not
      # approved is never shown here, small or large, so a product without
      # one gets the placeholder.
      @thumbnails = PreparedImage.first_approved_urls(ids)
      # The shop's status of each row, by the rules of the section "Shop" (Admin::ShopLinks).
      @shop_links = ShopLinks.for_prepared(ids)
      # What happens next with those that are not in the shop, from the object the filter asks (Admin::ShopOutlook).
      @outlooks = @list.outlook.for(@shop_links.values)
      @open = ShopLinks.open_among(ids)
      @verdicts = ShopLinks.dry_run_verdicts(ids)
      @step_notes = @list.step_notes(ids)
      # Main or side is named on a row only while the rule holds (#121): until a franchise is main, it says nothing.
      @standing_named = Imports::Standing.any_main?
      # A search, a select or a page link reloads the frame alone: the list, its tabs and its chips,
      # without the bar's readers.
      return render(partial: "list") if turbo_frame_request_id == "prepared"

      # One reader for what the dashboard counts too (Admin::ShopNumbers, Admin::StatusLine).
      numbers = ShopNumbers.new
      @status = StatusLine.new(numbers: numbers)
      @mode = Imports::Automation::Mode.current
      @successors_proposed = numbers.successors_proposed
      @not_taken_in = numbers.not_prepared
      @proposed_franchises = numbers.franchises_to_confirm
      @running_discounts = DiscountList.running
      @budget = Ai::Budget.new.summary
      @ai_blocker = Imports::Pipeline.ai_blocker
      @stock = Stock::Status.counts
      @stock_read_at = numbers.stock_read_at
      # The scheduled run: what an owner set, and what it recorded.
      @last_run = ImportRun.recent.first
      @dry_runs = ShopLinks.dry_run_counts(PreparedProduct.in_state("ready"))
    end

    # Reads the shop's stock of every variant the import knows, in a job:
    # queries only (Stock::Reconciliation). Nothing schedules it.
    def reconcile_stock
      return redirect_to(admin_imports_path, alert: "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.") unless FeedSettings.shopify_configured?

      StockReconciliationJob.perform_later
      redirect_to admin_imports_path, notice: "Reading the shop's stock of every variant… Nothing is written. The numbers here follow once the job is done."
    end
  end
end
