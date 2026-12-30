# One upload of StoreMate's purchases export (#107; docs/SHOPIFY.md,
# "StoreMate's export"). Its row is kept for good, with its counts; its
# purchases (StorematePurchase) only while it is one of the two that matter:
#
# * read: the preview. The next upload discards it.
# * in_use: a person confirmed it. The proposals at a take-over rest on it.
# * replaced: a newer upload was confirmed. Its purchases are gone.
# * discarded: never confirmed. Its purchases are gone.
#
# A reading of StoreMate's API is a row here too (source "api", #21;
# docs/SHOPIFY.md, "StoreMate over its API"), in states of its own, so that
# nothing that looks for an upload by its state finds one:
#
# * kept: the last good reading, the only one with its purchases. Nothing
#   uses it yet.
# * passed: an older one, its counts alone.
# * refused: an answer that was not taken, with the sentence that says why.
#
# Of readings only the last READINGS_KEPT rows stay beside the kept one.
#
# An upload is written under Stock::Storemate::Lock, a reading under
# Stock::Storemate::ReadingLock. Nothing here records a purchase (Purchase)
# or writes stock.
class StoremateUpload < ApplicationRecord
  STATES = { "upload" => %w[read in_use replaced discarded], "api" => %w[kept passed refused] }.freeze
  # About two days of hourly readings: enough to see from when a number moved.
  READINGS_KEPT = 48
  # Without a good reading for this long ops:check says so (#21).
  READING_OLD_AFTER = 3.hours
  # How many unreadable rows are listed; the count names them all.
  UNREADABLE_LISTED = 100
  # After it, the pages warn that sales since then are missing.
  OLD_AFTER = 24.hours

  has_many :purchases, -> { order(:line) }, class_name: "StorematePurchase", inverse_of: :upload

  validates :uploaded_by, presence: true
  validates :state, inclusion: { in: ->(upload) { STATES.fetch(upload.source, []) } }

  scope :recent, -> { order(id: :desc) }
  # What a person uploaded; what StoreMate's API answered.
  scope :uploaded, -> { where(source: "upload") }
  scope :readings, -> { where(source: "api") }

  # The upload the proposals rest on, or nil.
  def self.current = find_by(state: "in_use")
  # The upload that waits for its confirmation, or nil.
  def self.preview = find_by(state: "read")

  # The last good reading of StoreMate's API, or nil.
  def self.reading = find_by(state: "kept")
  # The last time StoreMate was asked and answered or did not: the kept reading or a refusal, or nil.
  def self.last_reading = readings.order(last_read_at: :desc, id: :desc).first

  def self.forget_old_readings!
    old = readings.where.not(state: "kept").order(last_read_at: :desc, id: :desc).offset(READINGS_KEPT).pluck(:id)
    where(id: old).delete_all if old.any?
  end

  def read? = state == "read"
  def in_use? = state == "in_use"
  # Whether its purchases are still kept.
  def rows? = read? || in_use?

  # The owner's day it was uploaded on. The export does not say when it was made.
  def day = FeedSettings.business_day(created_at)

  # The time a sale after which is certainly not in it: that of the older of
  # the two files, the export taken as made when it was uploaded.
  def as_of = [ created_at, sales_exported_at ].compact.min
  def old?(now = Time.current) = as_of < now - OLD_AFTER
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
  def pass!
    raise ActiveRecord::ReadOnlyRecord, "Only the kept reading is passed." unless state == "kept"

    transaction do
      update!(state: "passed", unlinked_sales: {}, unlinked_sales_titles: [])
      delete_rows!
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

  # A statement of its own: delete_all of the association would try to
  # detach the rows instead.
  def delete_rows! = StorematePurchase.where(storemate_upload_id: id).delete_all
end
