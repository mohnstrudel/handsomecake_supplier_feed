# Reads the shop's stock of every variant the import knows and records it
# (Stock::Reconciliation): queries only. The admin interface queues it;
# nothing schedules it.
class StockReconciliationJob < ApplicationJob
  queue_as :default

  def perform
    return EventLog.info("stock.reconcile_skipped", reason: "not_configured") unless FeedSettings.shopify_configured?

    Stock::Reconciliation.new.call
  rescue Shopify::Error => e
    # Not retried: the next reading is a person's to start.
    EventLog.error("stock.reconcile_failed", error: e.class.name)
  end
end
