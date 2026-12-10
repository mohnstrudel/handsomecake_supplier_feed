# The answer to one fingerprinted request (Ai::Request#fingerprint). A request
# with the same fingerprint is answered from here and costs nothing.
class AiResult < ApplicationRecord
  belongs_to :ai_request, optional: true

  validates :fingerprint, format: { with: /\A[0-9a-f]{64}\z/ }, uniqueness: true
  validates :provider, :model, :purpose, :prompt_version, presence: true

  def refused? = refusal.present?
end
