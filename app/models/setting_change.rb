# One change of a setting: saved or cleared on the settings page, cleared by
# bin/rails settings:clear, or taken over from Heroku; by whom, from which
# value and source to which. Written by FeedSettings::Save only, with the
# change itself; never changed or deleted afterwards. A personal value is
# not kept (values_kept false): the row says who and when.
class SettingChange < ApplicationRecord
  ACTIONS = %w[saved cleared taken_over].freeze
  SOURCES = %w[page heroku default].freeze
  NOTE = 200

  validates :key, presence: true, format: { with: /\A[A-Z][A-Z0-9_]*\z/ }
  validates :action, inclusion: { in: ACTIONS }
  validates :source_before, :source_after, inclusion: { in: SOURCES }, allow_nil: true
  validates :changed_by, presence: true
  validates :note, length: { maximum: NOTE }

  before_create { raise ActiveRecord::ReadOnlyRecord, "A change of a setting is written by FeedSettings::Save only." unless FeedSettings::Save.writing? }
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A change of a setting is kept, never deleted." }

  def readonly? = persisted?
end
