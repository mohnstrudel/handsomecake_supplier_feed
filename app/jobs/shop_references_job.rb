# Reads the shop's references again on behalf of the button "Read the shop's
# entries again" on a prepared product's page (owner, 2026-12-14; #73): an
# edition or a colour a person created in Shopify shows up at once in the
# variants' lists and in the proposal.
#
# The job reads, never the request: Shopify::ReferenceReading with a client
# built to read, queries only, nothing retried. Then, where it was given a
# prepared product, it prepares that product (ProductPreparationJob), whatever
# the reading's outcome, so that the page stops waiting and the steps whose
# input changed run. The reading asks no model; the preparation obeys the
# switches and budgets of every run. Nothing schedules it. by: who pressed
# the button, handed on to the preparation (Shopify::AutoPreview, #97).
class ShopReferencesJob < ApplicationJob
  queue_as :default

  def perform(prepared_product_id = nil, by: nil)
    outcome = Shopify::ReferenceReading.new(client: Shopify::Client.new).call
    EventLog.info("shopify.references_requested", outcome: outcome.code, prepared_product: prepared_product_id)
    ProductPreparationJob.perform_now(prepared_product_id, by: by) if prepared_product_id
  ensure
    # Whatever happened, the page is no longer waiting.
    PreparedProduct.where(id: prepared_product_id).update_all(run_requested_at: nil) if prepared_product_id
  end
end
