# A value saved on the settings page for one key of FeedSettings::Registry
# (docs/ENVIRONMENT.md). FeedSettings.raw reads it before the environment.
# A secret is never a row: the registry, this model and the database refuse
# its key (AGENTS.md, rule 10).
#
# Nothing in this version writes a row: the page reads only (#76, part 1).
class Setting < ApplicationRecord
  validates :key, presence: true, uniqueness: true, format: { with: /\A[A-Z][A-Z0-9_]*\z/ }
  validates :saved_by, presence: true
  validate :key_is_movable
  validate :value_is_accepted

  private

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
