# The content review of one image file (Ai::Tasks::ReviewGallery), identified
# by the SHA-256 of its bytes: the same file in two products is reviewed once.
# It says what a model saw; the supplier's image row is not touched.
class ImageReview < ApplicationRecord
  STATUSES = %w[approved manual_review excluded].freeze
  BASES = %w[contact_sheet single_image].freeze

  belongs_to :ai_request, optional: true

  validates :sha256, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :provider, :model, :prompt_version, :rules_version, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :basis, inclusion: { in: BASES }
  validates :sha256, uniqueness: { scope: %i[provider model prompt_version rules_version] }

  scope :by, lambda { |provider:, model:, prompt_version:, rules_version:|
    where(provider: provider, model: model, prompt_version: prompt_version, rules_version: rules_version)
  }

  def approved? = status == "approved"
  def excluded? = status == "excluded"
  def manual_review? = status == "manual_review"
end
