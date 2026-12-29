# One reading of the pictures of the shop's compared products, started by a
# person with the button "Read the shop's pictures" of the page "Shop
# inventory" (#165; docs/SHOPIFY.md, "The pictures of the comparison"):
#
# * reading:  asked for; ShopPicturesJob works on it, slice by slice. At most one.
# * complete: every picture was asked for, and what was not answered a few times.
# * failed:   it stopped, and says why. What was read by then is kept, and
#             the next reading goes on from there.
#
# slices counts how many slices took it up, each once (#claim!): a slice
# that is started twice, or after a later one, finds that it is not its turn.
class ShopPictureReading < ApplicationRecord
  STATES = %w[reading complete failed].freeze
  # After this long without a sign of life the page offers the button again.
  # Longer than a restart in the middle takes to be made up for
  # (ShopPicturesJob::RESUME_AFTER).
  WAIT = 15.minutes
  FAILURE_LIMIT = 500
  BROKEN_OFF = "The reading had not moved for #{WAIT.inspect} when the next one was asked for. What it had read is kept.".freeze

  validates :requested_by, :shop_domain, presence: true
  validates :state, inclusion: { in: STATES }

  scope :recent, -> { order(id: :desc) }
  scope :of_shop, ->(domain = FeedSettings.shopify_shop_domain) { where(shop_domain: domain.to_s) }

  STATES.each { |name| define_method(:"#{name}?") { state == name } }

  class << self
    def latest = of_shop.recent.first
    def last_complete = of_shop.where(state: "complete").recent.first

    # The products that had no picture in the shop when the addresses were
    # last read, and when that was: shop_pictures holds what that reading found.
    def last_addressed = where.not(addresses_at: nil).recent.first

    # Asks for a reading, one at a time: the new row, or nil where one is
    # still at work. One that stands still is closed first.
    def request!(by:, domain: FeedSettings.shopify_shop_domain, now: Time.current)
      transaction do
        waiting = lock.find_by(state: "reading")
        next nil if waiting&.pending?(now)

        waiting&.fail!(BROKEN_OFF, now: now)
        create!(requested_by: by, shop_domain: domain, state: "reading", created_at: now)
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end
  end

  # Takes the reading up for the slice of this number, once.
  def claim!(slice, now: Time.current)
    claimed = self.class.where(id: id, state: "reading", slices: slice)
                  .update_all([ "slices = slices + 1, started_at = COALESCE(started_at, :now), worked_at = :now, updated_at = :now", { now: now } ]) == 1
    reload
    claimed
  end

  # A sign of life. False where the reading was closed meanwhile.
  def alive!(now: Time.current) = self.class.where(id: id, state: "reading").update_all(worked_at: now, updated_at: now) == 1

  # Whose turn it is: whether the slice of this number was not started yet.
  def turn?(slice) = reading? && slices == slice
  def pending?(now = Time.current) = reading? && (worked_at || created_at) > now - WAIT

  # Keeps the addresses of a complete reading (ShopPicture.replace!), all of
  # them or nothing. False where the reading was closed meanwhile.
  def keep!(found, now: Time.current)
    transaction do
      next false unless self.class.lock.find_by(id: id, state: "reading")

      update!(pictures_count: ShopPicture.replace!(found), products_count: found.size,
              without_pictures: found.select { |_, pictures| pictures.empty? }.keys, addresses_at: now, worked_at: now)
    end
  end

  def complete!(now: Time.current) = close(state: "complete", finished_at: now, updated_at: now)

  def fail!(why, error: nil, now: Time.current)
    close(state: "failed", failure: why.to_s.truncate(FAILURE_LIMIT), error_class: error&.class&.name, finished_at: now, updated_at: now)
  end

  private

  def close(**values)
    closed = self.class.where(id: id, state: "reading").update_all(values) == 1
    reload
    closed
  end
end
