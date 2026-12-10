# Prepares one product on behalf of an admin action: the same pipeline as
# every other run, with the same switches and budgets.
class ProductPreparationJob < ApplicationJob
  queue_as :default

  def perform(prepared_product_id, force: [])
    prepared = PreparedProduct.find_by(id: prepared_product_id) or return
    Imports::Pipeline.new(prepared, run_key: "admin-#{prepared.id}-#{Time.current.utc.strftime('%Y%m%d%H%M%S')}").run(force: force)
  ensure
    # Whatever happened, the request is no longer waiting: the page stops
    # refreshing and shows how the steps ended.
    PreparedProduct.where(id: prepared_product_id).update_all(run_requested_at: nil)
  end
end
