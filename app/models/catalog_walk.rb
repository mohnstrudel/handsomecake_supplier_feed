# One reading of a supplier's catalogue pages from the first to the last,
# cards only (#114, part 2; owner, 2026-12-23; docs/ARCHITECTURE.md, "The
# catalogue walk"). A person starts it (bin/rails suppliers:catalogue), the
# hourly synchronisation reads it on in slices
# (Synchronization::CatalogueWalk), and a person stops or resumes it.
#
#   open      is read on by the next slice
#   complete  reached a page without a next link, and saw about as many
#             cards as the catalogue said it has
#   blocked   the supplier refused, or three slices in a row ended in an
#             error: it goes on only once a person resumes it (rule 7)
#   stopped   a person ended it; it is never read on
#
# At most one per supplier is unfinished (open or blocked). A walk is never
# deleted: the cards name the walks that saw them.
class CatalogWalk < ApplicationRecord
  STATUSES = %w[open complete blocked stopped].freeze
  UNFINISHED = %w[open blocked].freeze
  # How long a complete walk says what the catalogue shows.
  CURRENT_FOR = 30.days
  # "Not on the catalogue" is said only after this many complete walks: a
  # walk is a snapshot taken over hours, and a listing removed above its
  # position pulls a card across a page boundary, where it can be missed.
  WALKS_FOR_ABSENCE = 2
  # Slices in a row that may end in an error before a person has to look.
  MAX_ERRORS_IN_A_ROW = 3
  # A walk is complete only where it saw at least this share of the listings
  # the catalogue said it has. The rest is room for what the walk cannot
  # see: a listing published while it reads appears before its first page.
  # Far short of the stated number, a page without a next link was not the
  # catalogue's end.
  COMPLETE_FROM_PERCENT = 95
  # The largest number of listings the column holds; a page that states
  # more states nothing.
  MAX_STATED_TOTAL = (2**31) - 1

  # What a person asked for cannot be done as the walks stand.
  class Refused < StandardError; end

  belongs_to :supplier

  validates :status, inclusion: { in: STATUSES }
  validates :started_by, :started_at, :start_url, presence: true

  scope :unfinished, -> { where(status: UNFINISHED) }
  scope :complete, -> { where(status: "complete") }
  scope :latest_first, -> { order(started_at: :desc, id: :desc) }
  # The complete walks that still say what the catalogue shows.
  scope :current, ->(now = Time.current) { complete.where(completed_at: (now - CURRENT_FOR)..) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A walk of the catalogue is kept for good." }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  def unfinished? = UNFINISHED.include?(status)

  # Whether a slice may not read yet: the supplier limited the rate.
  def waiting?(now = Time.current) = waits_until.present? && waits_until > now

  # Whether the walk can bear "not on the catalogue" (.absence_basis). It was
  # told how many listings the catalogue has, so that it could not complete
  # far short of them; and it kept every card it read: a card no ID could be
  # read from may be the very listing that is asked about, and the answer
  # moves stock, so one such card is enough to say nothing.
  def bears_absence? = complete? && stated_total.present? && cards_not_kept.zero?

  # How many cards the walk has to have seen to be complete, by what the
  # catalogue said it has; nil where no page said so.
  def cards_needed = stated_total && (stated_total * COMPLETE_FROM_PERCENT / 100r).ceil

  # When the walk last moved: a page read, or its start.
  def moved_at = last_read_at || started_at

  class << self
    def unfinished_for(supplier) = unfinished.find_by(supplier_id: supplier.id)

    def latest_for(supplier) = where(supplier_id: supplier.id).latest_first.first

    def latest_complete_for(supplier) = complete.where(supplier_id: supplier.id).order(completed_at: :desc, id: :desc).first

    # Opens a walk. It reads nothing: the next hourly synchronisation does.
    # The catalogue's address is the adapter's of this moment, and the walk
    # keeps it.
    def start!(supplier, by:, now: Time.current)
      raise Refused, "Say who starts the walk (BY)." if by.blank?
      raise Refused, "#{supplier.slug} is not an active supplier." unless supplier.active

      address = supplier.adapter_instance.catalog_start_url
      create!(supplier: supplier, status: "open", started_by: by.to_s.strip, started_at: now, start_url: address).tap do |walk|
        EventLog.info("walk.started", supplier: supplier.slug, walk: walk.id)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Refused, "A walk of #{supplier.slug} is unfinished already (#{unfinished_for(supplier)&.status}). Stop it first, or resume it."
    end

    # The older of the two latest complete walks that can bear it
    # (#bears_absence?), where both still say what the catalogue shows and
    # both began at the same address; nil otherwise. A listing known before
    # that walk began, which neither of the two nor anything since has seen,
    # is "not on the catalogue" (CatalogCard.absent?); without the two, that
    # is said of nothing.
    def absence_basis(supplier, now: Time.current) = absence_walks(supplier, now: now)&.last

    # The two walks of the basis, the later one first; nil without a basis.
    def absence_walks(supplier, now: Time.current)
      bearing = current(now).where(supplier_id: supplier.id).where.not(stated_total: nil).where(cards_not_kept: 0)
      latest = bearing.order(completed_at: :desc, id: :desc).first
      return nil if latest.nil?

      together = bearing.where(start_url: latest.start_url).order(completed_at: :desc, id: :desc).limit(WALKS_FOR_ABSENCE).to_a
      together if together.size == WALKS_FOR_ABSENCE
    end
  end

  # A person ends the walk. What it read stays.
  def stop!(by:, now: Time.current)
    raise Refused, "Say who stops the walk (BY)." if by.blank?

    with_lock do
      raise Refused, "The walk is #{status}: there is nothing to stop." unless unfinished?

      update!(status: "stopped", stopped_by: by.to_s.strip, stopped_at: now)
    end
    EventLog.info("walk.stopped", supplier: supplier.slug, walk: id)
    self
  end

  # A person lets a blocked walk go on, once the reason is known (rule 7).
  def resume!(by:, now: Time.current)
    raise Refused, "Say who resumes the walk (BY)." if by.blank?

    raise Refused, "#{supplier.slug} is not an active supplier: nothing would read the walk on." unless supplier.active

    with_lock do
      raise Refused, "The walk is #{status}: only a blocked walk is resumed." unless blocked?

      update!(status: "open", resumed_by: by.to_s.strip, resumed_at: now, errors_in_a_row: 0, waits_until: nil)
    end
    EventLog.info("walk.resumed", supplier: supplier.slug, walk: id)
    self
  end

  # The supplier refused (or the walk keeps failing): nothing is read until a
  # person resumes it. Only an open walk is blocked.
  def block!(error_class, now: Time.current)
    with_lock do
      next unless open?

      update!(status: "blocked", blocked_at: now, last_error: error_class.to_s, last_error_at: now)
      EventLog.error("walk.blocked", supplier: supplier.slug, walk: id, error: error_class.to_s)
    end
    self
  end

  # The supplier limited the rate: no slice before the next business day.
  def wait!(error_class, now: Time.current)
    with_lock do
      next unless open?

      day = FeedSettings.business_day(now) + 1
      update!(waits_until: FeedSettings.business_time_zone.local(day.year, day.month, day.day), last_error: error_class.to_s, last_error_at: now)
      EventLog.warn("walk.waits", supplier: supplier.slug, walk: id, error: error_class.to_s, until: waits_until.utc.iso8601)
    end
    self
  end
end
