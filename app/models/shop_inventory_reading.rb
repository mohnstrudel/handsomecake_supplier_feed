# One reading of the shop's whole inventory, started by a person on the page
# "Shop inventory" (#51; docs/SHOPIFY.md, "The shop's inventory"). Its
# row is kept for good, with its counts and its outcome; its variants
# (ShopInventoryItem) only while it is the complete one:
#
# * reading:  asked for; the job has it, or will. At most one.
# * complete: read to the last variant and checked against the shop's own
#             counts. At most one: the one the page shows.
# * replaced: a later reading was complete. Its variants are gone.
# * failed:   not read completely. It kept nothing, and says why.
#
# A reading is complete or it is not kept: what it did not read would look
# like "the shop has no such variant".
#
# What a reading stores is read by the page "Shop inventory" alone
# (Admin::InventoryList). No plan, dry run, write, link or take-over reads
# it: who writes reads the shop itself (AGENTS.md, "Whether the shop has a
# product is asked of a complete reading").
class ShopInventoryReading < ApplicationRecord
  STATES = %w[reading complete replaced failed].freeze
  # A reading that has not finished within this time is taken to have been
  # dropped or broken off: the page says so, and a new one may be asked for.
  WAIT = 15.minutes
  # After it, the page says that the numbers are old.
  OLD_AFTER = 24.hours
  # A stored sentence is no longer than this.
  FAILURE_LIMIT = 500
  BROKEN_OFF = "The reading was not finished: the background jobs may not be running, or the job was broken off. Nothing of it was kept.".freeze
  # How many rows one INSERT carries.
  SLICE = 1_000

  has_many :items, class_name: "ShopInventoryItem", inverse_of: :reading

  validates :requested_by, :shop_domain, presence: true
  validates :state, inclusion: { in: STATES }

  scope :recent, -> { order(id: :desc) }
  scope :of_shop, ->(domain = FeedSettings.shopify_shop_domain) { where(shop_domain: domain.to_s) }

  STATES.each { |name| define_method(:"#{name}?") { state == name } }

  class << self
    # The complete reading of the configured shop, or nil.
    def current = of_shop.find_by(state: "complete")
    # The reading that is asked for and not finished, whatever its age, or nil.
    def open = of_shop.find_by(state: "reading")
    # The latest reading that failed after the complete one, or nil: what the page says went wrong last.
    def last_failure = of_shop.where(state: "failed").where("id > ?", current&.id.to_i).recent.first

    # Asks for a reading, one at a time. Returns the new row, or nil where
    # one is still being read. One that was never finished is closed first.
    def request!(by:, domain: FeedSettings.shopify_shop_domain, now: Time.current)
      transaction do
        waiting = lock.find_by(state: "reading")
        next nil if waiting&.pending?(now)

        waiting&.fail!(BROKEN_OFF, now: now)
        create!(requested_by: by, shop_domain: domain, state: "reading", created_at: now)
      end
    rescue ActiveRecord::RecordNotUnique
      # Two requests at once: the other one has it.
      nil
    end
  end

  # Marks the reading as started, once. False when it was started before, or
  # is no longer wanted: the job then leaves it alone.
  def claim!(now: Time.current)
    claimed = self.class.where(id: id, state: "reading", started_at: nil).update_all(started_at: now) == 1
    reload
    claimed
  end

  # Waiting for the job, or being read.
  def pending?(now = Time.current) = reading? && (started_at || created_at) > now - WAIT
  # Asked for and neither finished nor still expected.
  def broken_off?(now = Time.current) = reading? && !pending?(now)
  def old?(now = Time.current) = finished_at.present? && finished_at < now - OLD_AFTER

  # Keeps a reading that was complete (Shopify::Inventory::Reading): its
  # variants, its counts, and the reading before it without its variants.
  # All of it or nothing. False where the reading is no longer wanted (a
  # person asked again after it was taken for broken off): nothing is kept.
  def complete!(found, now: Time.current)
    transaction do
      next false unless self.class.lock.find_by(id: id, state: "reading")

      self.class.where(state: "complete").where.not(id: id).find_each do |before|
        before.update!(state: "replaced")
        before.delete_items!
      end
      found.variants.each_slice(SLICE) do |slice|
        ShopInventoryItem.insert_all!(slice.map { |variant| ShopInventoryItem.row(variant).merge(shop_inventory_reading_id: id) })
      end
      update!(state: "complete", finished_at: now, location_id: found.location_id, location_name: found.location_name,
              products_count: found.variants.map(&:product_id).uniq.size, variants_count: found.variants.size)
      true
    end
  end

  # Closes a reading that was not complete. It keeps no variant. False
  # where it was closed before.
  def fail!(why, error: nil, now: Time.current)
    closed = self.class.where(id: id, state: "reading")
                 .update_all(state: "failed", failure: why.to_s.truncate(FAILURE_LIMIT), error_class: error&.class&.name, finished_at: now, updated_at: now) == 1
    reload
    closed
  end

  protected

  # A statement of its own: delete_all of the association would try to
  # detach the rows instead.
  def delete_items! = ShopInventoryItem.where(shop_inventory_reading_id: id).delete_all
end
