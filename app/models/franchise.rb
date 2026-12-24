# A franchise as the shop names it. "name" is what stands in a title: the
# short form where one is established ("Tensura"); "official_name" is the
# full title, kept for descriptions. Every spelling the franchise was met
# under is an alias, so that it is found again and never created twice.
class Franchise < ApplicationRecord
  STATUSES = %w[confirmed proposed].freeze
  ORIGINS = %w[shop model supplier manual].freeze
  CONFIDENCE = %w[high medium low].freeze

  has_many :aliases, class_name: "FranchiseAlias", dependent: :destroy, inverse_of: :franchise
  has_many :characters, class_name: "FranchiseCharacter", dependent: :destroy, inverse_of: :franchise
  has_many :prepared_products, dependent: :nullify

  validates :name, presence: true, uniqueness: { case_sensitive: false }
  validates :status, inclusion: { in: STATUSES }
  validates :origin, inclusion: { in: ORIGINS }
  validates :confidence, inclusion: { in: CONFIDENCE }, allow_nil: true
  # Main or side (#121): a person's word, nil while nobody sorted it
  # (Imports::Standing, the one reader of what it means for a product).
  validates :standing, inclusion: { in: Imports::Standing::VALUES }, allow_nil: true

  scope :confirmed, -> { where(status: "confirmed") }
  scope :proposed, -> { where(status: "proposed") }

  def confirmed? = status == "confirmed"
  def proposed? = status == "proposed"
  def sorted? = standing.present?

  # The title a description should mention at least once.
  def full_name = official_name.presence || name
end
