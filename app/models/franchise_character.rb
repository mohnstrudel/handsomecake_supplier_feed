class FranchiseCharacter < ApplicationRecord
  ORIGINS = %w[shop model supplier manual].freeze

  belongs_to :franchise, inverse_of: :characters

  validates :name, presence: true
  validates :name_key, presence: true, uniqueness: { scope: :franchise_id }
  validates :origin, inclusion: { in: ORIGINS }
end
