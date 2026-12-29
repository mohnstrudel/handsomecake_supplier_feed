# A dry run of the push, or a write resting on one, that a person asked for
# in the admin interface. The job claims it once and records what came of it
# (shop_push, a row of shop_pushes); it is never taken up a second time.
#
# activate: the dry run is one of activating the product's draft; maintain:
# one of a maintenance run (the stock, and the price, cost and warehouse
# location of a product the import created, or "Released in China" of one
# whose stock a person took over). A write has no kind of its
# own: it does what the dry run it confirms did.
#
# combined: "Push & activate" (#97; Shopify::PushAndActivate): a write that
# confirms the product's latest push as the page showed it, of any kind,
# and names the digest of the plan the page was made of (plan_digest). The
# job makes the dry runs its writes rest on itself. The unique index on
# confirms_id holds for it too: one push shown, one click.
#
# automatic: a dry run nobody clicked for, queued by a person's POST about
# the product (Shopify::AutoPreview). It is a dry run like the button's in
# everything but one: it lifts no doubt about a write
# (Shopify::PushAndActivate.doubt).
class ShopPushRequest < ApplicationRecord
  # A request that has not started, or not finished, within this time is
  # taken to have been dropped or broken off: the page says so, and a new
  # preview may be asked for.
  WAIT = 10.minutes

  belongs_to :prepared_product
  belongs_to :confirms, class_name: "ShopPush", optional: true
  belongs_to :shop_push, optional: true

  validates :requested_by, presence: true
  validates :confirms, presence: true, unless: :dry_run?
  validates :shop_domain, presence: true, unless: :dry_run?
  validates :plan_digest, presence: true, if: :combined?
  validates :plan_digest, absence: true, unless: :combined?

  scope :recent, -> { order(id: :desc) }

  # Whether the request is about activating the draft: said for a dry run,
  # taken from the confirmed dry run for a write.
  def activation? = dry_run? ? activate? : confirms&.activation? == true
  def maintenance? = dry_run? ? maintain? : confirms&.maintenance? == true

  # Marks the request as started, once. False when it was started before:
  # the job then leaves it alone.
  def claim!(now: Time.current)
    claimed = self.class.where(id: id, started_at: nil).update_all(started_at: now) == 1
    reload
    claimed
  end

  def finish!(push, now: Time.current)
    update_columns(finished_at: now, shop_push_id: push&.id)
  end

  def finished? = finished_at.present?

  # Waiting for the job, or being worked on.
  def pending?(now = Time.current) = !finished? && (started_at || created_at) > now - WAIT

  # Started and never finished: what was sent, if anything, is not known
  # here. A person looks at the shop.
  def interrupted?(now = Time.current) = !finished? && started_at.present? && started_at <= now - WAIT

  # Never taken up: the background jobs may not be running. Taken up later,
  # the job checks everything again; a write then finds its dry run too old.
  def unclaimed?(now = Time.current) = !finished? && started_at.nil? && created_at <= now - WAIT
end
