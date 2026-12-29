# Reads the shop's whole inventory on behalf of the button "Read the shop's
# inventory" of the page "Shop inventory" (#51; docs/SHOPIFY.md, "The
# shop's inventory"), and keeps it where it was complete.
#
# The job reads, never the request: Shopify::Inventory with a client built
# to read, queries only. It writes the reading's row and its variants
# (shop_inventory_readings, shop_inventory_items), when a product was first
# found, and what the reading says about the latest stock file
# (InventoryFiles::Check) and nothing else: no link, no stock entry, no
# number on a variant the import knows, no push, no further job. A reading
# that was not complete keeps nothing and says why.
# It is taken up once and never retried: the next reading is a person's to
# start. Nothing schedules it.
class ShopInventoryJob < ApplicationJob
  queue_as :default

  NOT_CONFIGURED = "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.".freeze
  OTHER_SHOP = "The shop's domain changed after the reading was asked for. Nothing was read.".freeze
  BROKE = "The reading broke off with an error of the application. Nothing of it was kept.".freeze

  def perform(reading_id)
    reading = ShopInventoryReading.find_by(id: reading_id) or return
    # Taken up once: a second run of the job finds the reading started.
    return unless reading.claim!
    return refuse(reading, NOT_CONFIGURED) unless FeedSettings.shopify_configured?
    return refuse(reading, OTHER_SHOP) unless reading.shop_domain == FeedSettings.shopify_shop_domain

    found = Shopify::Inventory.new(client: Shopify::Client.new).call
    kept = reading.complete!(found)
    # What the reading says about the stock file made before it, if there is one (docs/SHOPIFY.md, "The stock file").
    InventoryFiles::Check.note!(Admin::InventoryList.new({}, reading: reading, wait: Admin::InventoryTurn::WAIT_OF_JOB)) if kept
    EventLog.info("shopify.inventory_read", reading: reading.id, kept: kept, products: found.variants.map(&:product_id).uniq.size, variants: found.variants.size)
  rescue Shopify::Error => e
    # The message is the application's own sentence, or Shopify's cleaned of credentials (Shopify::Client).
    reading.fail!(e.message, error: e)
    EventLog.error("shopify.inventory_failed", reading: reading.id, error: e.class.name)
  rescue StandardError => e
    reading.fail!(BROKE, error: e) if reading&.reading?
    raise
  end

  private

  def refuse(reading, why)
    reading.fail!(why)
    EventLog.info("shopify.inventory_failed", reading: reading.id, error: nil)
  end
end
