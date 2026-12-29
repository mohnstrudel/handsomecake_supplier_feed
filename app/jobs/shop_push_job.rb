# Writes one prepared product into the shop, after a person confirmed a dry
# run of it in the admin interface (docs/SHOPIFY.md, "Pushing from the admin
# interface"). It is one of the four places a client that may write is
# built; the others are the task shopify:push, the scheduled run's writer
# (its drafts in the stages drafts and activate, the stock with "Released in China" under
# IMPORT_AUTOMATION_STOCK, the activation of its own drafts in the stage
# activate) and FranchisePushJob, for the entry of one franchise
# (AGENTS.md).
#
# What it writes is what was confirmed and nothing else: for a confirmed
# dry run, what that was of: a push (a new draft, or what the shop's
# product lacks), the activation of a draft or a maintenance run; for
# "Push & activate" (#97, a combined request; Shopify::PushAndActivate), a
# push and then the activation of that draft, each a run of its own that
# rests on a dry run the job made for that person just before. Such a dry
# run carries its write only where it has the digest of the plan the page
# showed, notes nothing and plans no step the push shown did not name; the
# dry run of the activation plans the status and nothing else.
#
# Everything a write rests on is checked again when the job runs, not only
# when it was asked for: the switch (SHOPIFY_ADMIN_PUSH_ENABLED), who asked
# (an administrator who still is one), which product (the one the confirmed
# dry run was of) and which shop (the domain the confirmation page named is
# the one configured now). What fails at the start is recorded as a blocked
# write, and nothing is sent, not even a query. Whether the dry run still
# holds is checked by Shopify::Push under the product's lock
# (Shopify::Preview). "Push & activate" asks all of it again before each of
# its writes; what fails before its second write leaves the draft its first
# one wrote, and the row says so.
#
# A request is taken up once (ShopPushRequest#claim!): a job that runs again,
# because a worker stopped and Solid Queue handed it back, sends nothing. It
# is never retried: what a broken write sent is for a person to look at.
class ShopPushJob < ApplicationJob
  queue_as :default

  # The runs that create or complete: neither an activation nor a maintenance run.
  PUSHES = %w[create complete].freeze
  NOTHING_SENT = "Nothing was sent.".freeze
  NOT_RELEASED = "Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED). #{NOTHING_SENT}".freeze

  def perform(request_id)
    request = ShopPushRequest.find_by(id: request_id) or return
    return if request.dry_run? || !request.claim!

    push = write(request)
    request.finish!(push)
    read_for_activation(request, push)
  rescue StandardError
    # A push that broke has recorded how far it got; the request is over.
    request.finish!(nil) if request&.started_at && !request.finished?
    raise
  end

  private

  # A push that left a complete draft the import created is followed by the
  # dry run of its activation, without a click (#97; Shopify::AutoPreview):
  # a job of its own that sends queries only. The activation itself stays a
  # run a person confirms.
  def read_for_activation(request, push)
    return unless push&.done? && !push.dry_run? && PUSHES.include?(push.action) && push.product_status == Shopify::ProductState::DRAFT

    Shopify::AutoPreview.request(request.prepared_product.reload, by: request.requested_by, activate: true)
  end

  def write(request)
    prepared = request.prepared_product
    preview = request.confirms
    by = request.requested_by
    confirmation = Shopify::WriteConfirmation.new(by: by, products: [ prepared.id ] & [ preview&.prepared_product_id ], shop: request.shop_domain)
    reason = refusal(request, confirmation)
    return refuse(request, *reason) if reason

    # Built here, for this request only, once all of it was said again.
    confirmed = FeedSettings.shopify_admin_push_enabled? && admin?(by) && confirmation.confirmed?
    client = Shopify::Client.new(allow_mutations: confirmed)
    seal = Seal::Client.new(allow_writes: confirmed)
    return chain(request, client, seal, confirmed) if request.combined?

    Shopify::Push.new(by: by, client: client, seal: seal, write: confirmed, activate: preview.activation?, maintain: preview.maintenance?).call(prepared, confirms: preview)
  rescue Imports::Busy => e
    # A write of one kind: Shopify::Push did not get the product's lock and
    # sent nothing. ("Push & activate" records this itself, with what its
    # runs sent before.)
    refuse(request, "product_busy", "#{e.message} Nothing was sent: read the shop again and confirm anew.")
  end

  # "Push & activate": the runs of one request, with the one pair of clients
  # built for it. Before each of its writes everything is said again, with
  # the settings and the administrators as they are then.
  def chain(request, client, seal, confirmed)
    again = lambda do
      said = Shopify::WriteConfirmation.new(by: request.requested_by, products: [ request.prepared_product_id ], shop: request.shop_domain)
      # The chain says itself what its runs sent before this one.
      refusal(request, said)&.then { |code, detail| [ code, detail.delete_suffix(" #{NOTHING_SENT}") ] }
    end
    Shopify::PushAndActivate.new(request, client: client, seal: seal, write: confirmed, may_write: again).call
  end

  # [code, detail] when the write may not go ahead; nil when it may.
  def refusal(request, confirmation)
    return [ "push_not_released", NOT_RELEASED ] unless FeedSettings.shopify_admin_push_enabled?
    return [ "push_not_confirmed", "#{request.requested_by} is not an administrator (any more). Nothing was sent." ] unless admin?(request.requested_by)

    case confirmation.missing
    when :name then [ "push_not_confirmed", "The write names no one who asked for it. Nothing was sent." ]
    when :products then [ "push_not_confirmed", "The confirmed dry run is of another product. Nothing was sent." ]
    when :shop then [ "push_not_confirmed", "The write was confirmed for #{request.shop_domain}, and the shop configured now is #{confirmation.domain || 'none'}. Nothing was sent." ]
    end
  end

  def admin?(email) = email.present? && AdminUser.exists?(email: email)

  def refuse(request, code, detail)
    ShopPush.refused!(request.prepared_product, by: request.requested_by, dry_run: false, code: code, detail: detail)
  end
end
