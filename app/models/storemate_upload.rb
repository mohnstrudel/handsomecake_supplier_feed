# One upload of StoreMate's purchases export (#107; docs/SHOPIFY.md,
# "StoreMate's export"). Its row is kept for good, with its counts; its
# purchases (StorematePurchase) only while it is one of the two that matter:
#
# * read: the preview. The next upload discards it.
# * in_use: a person confirmed it. The proposals at a take-over rest on it.
# * replaced: a newer upload was confirmed. Its purchases are gone.
# * discarded: never confirmed. Its purchases are gone.
#
# Written under Stock::Storemate::Lock. Nothing here records a purchase
# (Purchase) or writes stock.
class StoremateUpload < ApplicationRecord
  STATES = %w[read in_use replaced discarded].freeze
  # How many unreadable rows are listed; the count names them all.
  UNREADABLE_LISTED = 100

  has_many :purchases, -> { order(:line) }, class_name: "StorematePurchase", inverse_of: :upload

  validates :uploaded_by, presence: true
  validates :state, inclusion: { in: STATES }

  scope :recent, -> { order(id: :desc) }

  # The upload the proposals rest on, or nil.
  def self.current = find_by(state: "in_use")
  # The upload that waits for its confirmation, or nil.
  def self.preview = find_by(state: "read")

  def read? = state == "read"
  def in_use? = state == "in_use"
  # Whether its purchases are still kept.
  def rows? = read? || in_use?

  # The owner's day it was uploaded on. The export does not say when it was made.
  def day = FeedSettings.business_day(created_at)

  def discard!
    raise ActiveRecord::ReadOnlyRecord, "Only a preview is discarded." unless read?

    transaction do
      update!(state: "discarded")
      delete_rows!
    end
  end

  # Makes the preview the upload in use, and the one before it a replaced
  # one without its purchases: both or neither.
  def use!(by:, now: Time.current)
    raise ActiveRecord::ReadOnlyRecord, "Only a preview is taken into use." unless read?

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
