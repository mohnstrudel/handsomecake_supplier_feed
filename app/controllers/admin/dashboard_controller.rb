module Admin
  class DashboardController < BaseController
    def show
      today = Time.current.beginning_of_day
      @stats = {
        total: Product.count,
        published: Product.published.count,
        new_today: Product.where(first_seen_at: today..).count,
        new_week: Product.where(first_seen_at: 7.days.ago..).count,
        pending: Product.pending.count,
        failed: Product.failed.count,
        missing_images: Product.without_images.count,
        unknown_price: Product.with_unknown_full_price.count,
        needs_review: Product.needing_review.count,
        sync_failures_week: SyncRun.unsuccessful.where(started_at: 7.days.ago..).count
      }
      @suppliers = Supplier.order(:name).to_a
      @last_success = @suppliers.filter_map(&:last_successful_sync_at).max
      @last_failure = SyncRun.unsuccessful.recent.includes(:supplier).first
      @recent_runs = SyncRun.recent.includes(:supplier).limit(8)
      @recent_products = Product.published.includes(:supplier, :variants).order(published_at: :desc, id: :desc).limit(8)
      @running = SyncRun.where(status: "running").exists?
      @shop = ShopNumbers.new
    end
  end
end
