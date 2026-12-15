# One change of a setting on the settings page: saved, cleared or taken over,
# by whom, from which value and source to which. Rows are only added, never
# changed or deleted. A personal value is not kept (values_kept false): the
# row says who and when.
#
# Nothing in this version writes a row: the page reads only (#76, part 1).
class SettingChange < ApplicationRecord
  ACTIONS = %w[saved cleared taken_over].freeze
  SOURCES = %w[page heroku default].freeze
  NOTE = 200

  validates :key, presence: true, format: { with: /\A[A-Z][A-Z0-9_]*\z/ }
  validates :action, inclusion: { in: ACTIONS }
  validates :source_before, :source_after, inclusion: { in: SOURCES }, allow_nil: true
  validates :changed_by, presence: true
  validates :note, length: { maximum: NOTE }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A change of a setting is kept, never deleted." }

  def readonly? = persisted?
end
