# One attempt to give a franchise a person confirmed its entry in the shop
# (#115; Franchises::ShopEntry, FranchisePushJob): who asked, which shop the
# button named, the similar entries the page showed, and what came of it.
# The ledger of that write, as shop_pushes is of a product's: the job
# claims a row once, and a finished row is never changed.
class FranchisePush < ApplicationRecord
  # created: the entry was created, and the shop shows it with its name
  # linked:  the shop had an entry of the name or a known spelling; nothing was sent
  # similar: the shop has a similar entry the page had not shown; nothing was sent
  # blocked: something stands in the way; nothing was sent
  # refused: the shop refused the creation
  # failed:  a request failed, and the shop created nothing
  # unknown: what the shop did is not known here; a person looks, and the
  #          next attempt reads the shop before it sends anything
  STATUSES = %w[created linked similar blocked refused failed unknown].freeze
  IN_SHOP = %w[created linked].freeze
  # An attempt that has not started, or not finished, within this time is
  # taken to have been dropped or broken off (as ShopPushRequest::WAIT).
  WAIT = 10.minutes
  NEVER_TAKEN_UP = "The attempt was never taken up: the background jobs may not have been running. Nothing was sent.".freeze
  NEVER_FINISHED = "The attempt started and never finished: whether the entry was created is not known here. Look in Shopify (Content, Metaobjects); " \
                   "another attempt reads the shop first and links the entry where it is there.".freeze

  belongs_to :franchise, optional: true

  validates :franchise_name, :requested_by, :shop_domain, presence: true
  validates :status, inclusion: { in: STATUSES }, allow_nil: true

  scope :unfinished, -> { where(finished_at: nil) }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # The latest attempt of each franchise: { franchise ID => attempt }.
  def self.latest_by_franchise(ids)
    return {} if ids.empty?

    from(where(franchise_id: ids).select("DISTINCT ON (franchise_pushes.franchise_id) franchise_pushes.*").reorder(:franchise_id, id: :desc), :franchise_pushes).index_by(&:franchise_id)
  end

  # Ends the attempts of a franchise that were dropped or broke off, so
  # that a person can ask again: one that never started sent nothing, and
  # the job cannot take it up afterwards (claim!); what one that started
  # sent is not known.
  def self.close_stale!(franchise, now: Time.current)
    unfinished.where(franchise_id: franchise.id).find_each do |push|
      next if push.pending?(now)

      where(id: push.id, finished_at: nil).update_all(
        finished_at: now, status: push.started_at ? "unknown" : "failed", detail: push.started_at ? NEVER_FINISHED : NEVER_TAKEN_UP
      )
    end
  end

  # Marks the attempt as started, once. False when it was started or ended
  # before: the job then leaves it alone.
  def claim!(now: Time.current)
    claimed = self.class.where(id: id, started_at: nil, finished_at: nil).update_all(started_at: now) == 1
    reload
    claimed
  end

  # result: a Franchises::ShopEntry::Result. Once: an attempt that was
  # ended meanwhile keeps what it was ended with.
  def finish!(result, now: Time.current)
    finished = self.class.where(id: id, finished_at: nil).update_all(
      finished_at: now, status: result.status, detail: result.detail, shopify_metaobject_id: result.shopify_metaobject_id,
      similar_entries: result.similar, steps: result.steps
    ) == 1
    reload
    finished
  end

  def finished? = finished_at.present?
  def in_shop? = IN_SHOP.include?(status)

  # Waiting for the job, or being worked on.
  def pending?(now = Time.current) = !finished? && (started_at || created_at) > now - WAIT
  # Started and never finished: what was sent, if anything, is not known here.
  def interrupted?(now = Time.current) = !finished? && started_at.present? && started_at <= now - WAIT
  # Never taken up: the background jobs may not be running.
  def unclaimed?(now = Time.current) = !finished? && started_at.nil? && created_at <= now - WAIT

  def readonly? = persisted? && finished_at_in_database.present?
  def destroy = raise(ActiveRecord::ReadOnlyRecord, "An attempt is kept as it was recorded.")
  def delete = destroy
end
