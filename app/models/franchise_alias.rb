class FranchiseAlias < ApplicationRecord
  belongs_to :franchise, inverse_of: :aliases

  validates :name, presence: true
  validates :name_key, presence: true, uniqueness: true
end
