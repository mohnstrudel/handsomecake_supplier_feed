# Reads the shop's stock of the variants the import knows and records it
# (Stock::Reconciliation): queries only. The admin interface queues it;
# nothing schedules it.
#
# awaiting: only the variants of products that were taken in for their stock
# and wait for a person to take it over (#51): their page asks for that.
class StockReconciliationJob < ApplicationJob
  queue_as :default

  def perform(awaiting: false)
    return EventLog.info("stock.reconcile_skipped", reason: "not_configured") unless FeedSettings.shopify_configured?

    Stock::Reconciliation.new.call(awaiting ? ShopVariant.where(shop_product: ShopProduct.awaiting_take_over) : ShopVariant.all)
  rescue Shopify::Error => e
    # Not retried: the next reading is a person's to start.
    EventLog.error("stock.reconcile_failed", error: e.class.name)
  end
end
