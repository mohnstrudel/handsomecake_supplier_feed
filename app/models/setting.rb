# A value saved on the settings page for one key of FeedSettings::Registry
# (docs/ENVIRONMENT.md). FeedSettings.raw reads it before the environment.
# A secret is never a row: the registry, this model and the database refuse
# its key (AGENTS.md, rule 10).
#
# FeedSettings::Save is the only writer (AGENTS.md, "Changing the
# settings"): a row is saved or removed there, with its change, and nowhere
# else.
class Setting < ApplicationRecord
  validates :key, presence: true, uniqueness: true, format: { with: /\A[A-Z][A-Z0-9_]*\z/ }
  validates :saved_by, presence: true
  validate :key_is_movable
  validate :value_is_accepted

  before_save :written_by_save
  before_destroy :written_by_save

  private

  def written_by_save
    raise ActiveRecord::ReadOnlyRecord, "A setting is written by FeedSettings::Save only." unless FeedSettings::Save.writing?
  end

  def key_is_movable
    errors.add(:key, "is not a setting the page takes") unless FeedSettings::Registry[key]&.movable?
  end

  def value_is_accepted
    definition = FeedSettings::Registry[key]
    return unless definition&.movable?

    result = FeedSettings::Types.cast(definition, value)
    result.errors.each { |message| errors.add(:value, message) } unless result.ok?
  end
end
