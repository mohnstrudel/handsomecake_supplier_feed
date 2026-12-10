# A dry run of the push for one prepared product, or of the activation of
# its draft, asked for in the admin interface (docs/SHOPIFY.md, "In the admin
# interface"). It reads the shop in a job, so that no request of the
# interface waits for the shop, and records what it found in shop_pushes. It
# sends queries only: the clients it uses are built to read.
class ShopPreviewJob < ApplicationJob
  queue_as :default

  def perform(request_id)
    request = ShopPushRequest.find_by(id: request_id) or return
    # Taken up once: a second run of the job finds the request started.
    return unless request.dry_run? && request.claim!

    request.finish!(preview(request))
  rescue StandardError
    # A push that broke has recorded how far it got; the request is over
    # either way, and a person can ask again.
    request.finish!(nil) if request&.started_at && !request.finished?
    raise
  end

  private

  def preview(request)
    Shopify::Push.new(by: request.requested_by, activate: request.activate?, maintain: request.maintain?).call(request.prepared_product)
  rescue Imports::Busy => e
    ShopPush.refused!(request.prepared_product, by: request.requested_by, dry_run: true, code: "product_busy", detail: "#{e.message} Nothing was read.")
  end
end
