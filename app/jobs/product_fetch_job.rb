# Fetches one product on behalf of an admin action or manual import.
# Runs in-process (see config.active_job.queue_adapter).
class ProductFetchJob < ApplicationJob
  queue_as :default

  def perform(product_id, recheck_images: false)
    product = Product.find_by(id: product_id) or return
    Synchronization::ProductSync.new(supplier: product.supplier).call(product, recheck_images: recheck_images)
  rescue Http::BlockedError, Http::RobotsDisallowedError, Http::RateLimitedError => e
    # Supplier-wide refusal: record it on the product and leave the request
    # queued (refetch_requested_at) for a later scheduled run.
    product&.update_columns(
      last_error: { "class" => e.class.name, "message" => e.message.truncate(500), "at" => Time.current.utc.iso8601 },
      updated_at: Time.current
    )
    EventLog.error("product.fetch_refused", product: product_id, error: e.class.name, message: e.message)
  end
end
