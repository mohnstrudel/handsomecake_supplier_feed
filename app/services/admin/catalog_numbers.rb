module Admin
  # The dashboard's numbers about the supplier catalog, from the database
  # alone: each number counted once, here, with the filter of the list its
  # tile or row links to (Admin::ProductsController#filtered,
  # Admin::SyncRunsController).
  class CatalogNumbers
    def initialize(now: Time.current)
      @now = now
    end

    def total = @total ||= Product.count
    # Listings whose details were extracted.
    def published = @published ||= Product.published.count
    # New at the supplier (Product::SUPPLIER_TIME) since midnight UTC: the list's "today" is the same boundary.
    def new_today = @new_today ||= Product.new_at_supplier_since(@now.beginning_of_day).count
    def new_week = @new_week ||= Product.new_at_supplier_since(@now - 7.days).count
    def pending = @pending ||= Product.pending.count
    def failed = @failed ||= Product.failed.count
    def missing_images = @missing_images ||= Product.without_images.count
    def unknown_price = @unknown_price ||= Product.with_unknown_full_price.count
    def needs_review = @needs_review ||= Product.needing_review.count
    # Failed, blocked or interrupted runs of the last seven days; a skipped run is none.
    def sync_failures_week = @sync_failures_week ||= SyncRun.unsuccessful.where(started_at: (@now - 7.days)..).count
  end
end
