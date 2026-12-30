# One upload of StoreMate's purchases export (#107; docs/SHOPIFY.md,
# "StoreMate's export"). Its row is kept for good, with its counts; its
# purchases (StorematePurchase) only while it is one of the two that matter:
#
# * read: the preview. The next upload discards it.
# * in_use: a person confirmed it.
# * replaced: a newer upload was confirmed. Its purchases are gone.
# * discarded: never confirmed. Its purchases are gone.
#
# A reading of StoreMate's API is a row here too (source "api", #21;
# docs/SHOPIFY.md, "StoreMate over its API"), in states of its own, so that
# nothing that looks for an upload by its state finds one:
#
# * kept: the last good reading.
# * waiting: a good one far from the kept one: a person looks first. The next
#   good reading takes its place.
# * passed: an older one, its counts alone.
# * left: a person left it alone. Its counts alone.
# * refused: an answer that was not taken, with the sentence that says why.
#
# The kept and the waiting one have their purchases. Of the others the last
# READINGS_KEPT rows stay, and beside them those a stock file or a take-over
# points at.
#
# Which of the two sources counts is a person's choice (STOREMATE_SOURCE), and
# .in_force is the one place that says which row that is: every proposal and
# every stock file rests on it.
#
# An upload is written under Stock::Storemate::Lock, a reading under
# Stock::Storemate::ReadingLock. Nothing here records a purchase (Purchase)
# or writes stock.
class StoremateUpload < ApplicationRecord
  STATES = { "upload" => %w[read in_use replaced discarded], "api" => %w[kept waiting passed left refused] }.freeze
  # The states of a row that still has its purchases.
  WITH_ROWS = %w[read in_use kept waiting].freeze
  # About two days of hourly readings: enough to see from when a number moved.
  READINGS_KEPT = 48
  # Without a good reading for this long ops:check and the page say so (#21).
  READING_OLD_AFTER = 3.hours
  # How many unreadable rows are listed; the count names them all.
  UNREADABLE_LISTED = 100
  # After it, the pages warn that sales since then are missing.
  OLD_AFTER = 24.hours
  # A sale this shortly before StoreMate's last load began may be missing in
  # it: clocks differ, and an order takes a moment to arrive (#21).
  SALES_MARGIN = 5.minutes

  has_many :purchases, -> { order(:line) }, class_name: "StorematePurchase", inverse_of: :upload

  validates :uploaded_by, presence: true
  validates :state, inclusion: { in: ->(upload) { STATES.fetch(upload.source, []) } }

  scope :recent, -> { order(id: :desc) }
  # What a person uploaded; what StoreMate's API answered.
  scope :uploaded, -> { where(source: "upload") }
  scope :readings, -> { where(source: "api") }

  # What StoreMate's units are taken from now, or nil: the upload in use, or
  # the kept reading where a person chose the API.
  def self.in_force = FeedSettings.storemate_api_counts? ? reading : current

  # The upload a person confirmed last, or nil.
  def self.current = find_by(state: "in_use")
  # The upload that waits for its confirmation, or nil.
  def self.preview = find_by(state: "read")

  # The last good reading of StoreMate's API, or nil.
  def self.reading = find_by(state: "kept")
  # The good reading that waits for a person, or nil.
  def self.waiting = find_by(state: "waiting")
  # The reading a person left alone in favour of the kept one, or nil: the
  # same answer does not wait again. Once the kept one is too old to propose
  # anything, it does: otherwise nothing would ever come after it.
  def self.left_alone
    kept = reading
    readings.where(state: "left").where("storemate_uploads.id > ?", kept.id).recent.first if kept && !kept.old?
  end
  # The last time StoreMate gave a good answer, whatever became of it, or nil.
  def self.last_good_at = readings.where(state: %w[kept waiting left]).maximum(:last_read_at)
  # The last time StoreMate was asked and answered or did not, or nil.
  def self.last_reading = readings.order(last_read_at: :desc, id: :desc).first

  def self.forget_old_readings!
    free = readings.where.not(state: WITH_ROWS).where.not(id: InventoryFile.where.not(storemate_upload_id: nil).select(:storemate_upload_id)).where.not(id: named_by_take_overs)
    old = free.order(last_read_at: :desc, id: :desc).offset(READINGS_KEPT).pluck(:id)
    where(id: old).delete_all if old.any?
  end

  # The readings the log of a take-over names (Imports::Decisions#take_over_stock).
  def self.named_by_take_overs
    ImportDecision.where(action: "take_over_stock").joins("CROSS JOIN LATERAL jsonb_path_query(details, '$.variants[*].export.upload') AS named").pluck(Arel.sql("named::bigint")).uniq
  end
  private_class_method :named_by_take_overs

  def api? = source == "api"
  def read? = state == "read"
  def in_use? = state == "in_use"
  def kept? = state == "kept"
  def waiting? = state == "waiting"
  # Whether it still is the one its source goes by.
  def stands? = api? ? kept? : in_use?
  # Whether its purchases are still kept.
  def rows? = WITH_ROWS.include?(state)

  # The owner's day it was uploaded on. The export does not say when it was made.
  def day = FeedSettings.business_day(created_at)

  # Up to when the sales are in it: for a reading what StoreMate says, nil
  # where it says nothing; for an upload the older of the two files, the
  # export taken as made when it was uploaded.
  def known_until = api? ? sales_known_until : [ created_at, sales_exported_at ].compact.min
  # The time up to which every sale is certainly in it, for a comparison with
  # another clock; nil where it is not known.
  def as_of = api? ? sales_known_until&.-(SALES_MARGIN) : known_until
  def old?(now = Time.current) = known_until.nil? || known_until < now - OLD_AFTER
  # The two files do not tell of the same time.
  def files_apart? = sales_exported_at.present? && (created_at - sales_exported_at).abs > OLD_AFTER

  # Whether it can be taken into use: a preview with at least one purchase that was read.
  def usable? = read? && purchases_count.positive?

  def discard!
    raise ActiveRecord::ReadOnlyRecord, "Only a preview is discarded." unless read?

    transaction do
      update!(state: "discarded")
      delete_rows!
    end
  end

  # A newer reading takes the place of this one: its counts stay.
  def pass! = put_away!("passed")

  # A person leaves the waiting reading alone: the kept one stays in force.
  def leave!(by:, now: Time.current)
    raise ActiveRecord::ReadOnlyRecord, "Only a waiting reading is left." unless waiting?

    put_away!("left", confirmed_by: by, confirmed_at: now)
  end

  # Makes the waiting reading the kept one, and passes the one before it.
  # by: the person who said so, nil where the two are near each other.
  def keep!(by: nil, now: Time.current)
    raise ActiveRecord::ReadOnlyRecord, "Only a waiting reading is kept." unless waiting?

    transaction do
      self.class.reading&.pass!
      update!(state: "kept", confirmed_by: by, confirmed_at: (now if by))
    end
  end

  # Makes the preview the upload in use, and the one before it a replaced
  # one without its purchases: both or neither.
  def use!(by:, now: Time.current)
    raise ActiveRecord::ReadOnlyRecord, "Only a preview with a purchase is taken into use." unless usable?

    transaction do
      if (before = self.class.current)
        before.update!(state: "replaced")
        before.delete_rows!
      end
      update!(state: "in_use", confirmed_by: by, confirmed_at: now)
    end
  end

  protected

  def put_away!(state, **attributes)
    raise ActiveRecord::ReadOnlyRecord, "Only a reading with its purchases is put away." unless kept? || waiting?

    transaction do
      update!(state: state, unlinked_sales: {}, unlinked_sales_titles: [], **attributes)
      delete_rows!
    end
  end

  # A statement of its own: delete_all of the association would try to
  # detach the rows instead.
  def delete_rows! = StorematePurchase.where(storemate_upload_id: id).delete_all
end
