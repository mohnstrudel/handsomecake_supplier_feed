# One image of a prepared product's gallery with the outcome of its content
# review. Only "approved" images are ever shown, uploaded or analysed.
#
# reviewed_status is what the content review found, status is what counts.
# They differ only through a person's decision, and a decision has limits:
# a person may leave any image out, and may approve an image the review
# could not decide about. What the review excluded stays excluded; a check
# constraint in the database says the same.
class PreparedImage < ApplicationRecord
  STATUSES = ImageReview::STATUSES
  DECISIONS = %w[approved excluded].freeze

  belongs_to :prepared_product, inverse_of: :images
  belongs_to :product_image
  belongs_to :image_review, optional: true

  validates :status, :reviewed_status, inclusion: { in: STATUSES }
  validates :decision, inclusion: { in: DECISIONS }, allow_nil: true
  validates :product_image_id, uniqueness: { scope: :prepared_product_id }
  validates :sha256, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true

  scope :approved, -> { where(status: "approved") }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  def self.decision_allowed?(decision, reviewed_status)
    case decision
    when nil, "excluded" then true
    when "approved" then reviewed_status == "manual_review"
    else false
    end
  end

  def decision_allowed?(decision) = self.class.decision_allowed?(decision, reviewed_status)

  # Takes over what the content review found for the file with this hash. A
  # person's decision stays while it is about the same file and the review
  # still leaves room for it.
  def record_review(sha256:, status:, reasons:, note:, image_review:)
    kept = decision if decision && self.sha256.present? && self.sha256 == sha256 && self.class.decision_allowed?(decision, status)
    assign_attributes(sha256: sha256, reviewed_status: status, reasons: reasons, note: note, image_review: image_review)
    assign_attributes(decision: nil, decided_by: nil, decided_at: nil) unless kept
    self.status = effective_status
    self
  end

  # A person's decision; nil takes it back.
  def decide(decision, by:, at: Time.current)
    raise ArgumentError, "The content review excluded this image; it cannot be approved." unless decision_allowed?(decision)

    assign_attributes(decision: decision, decided_by: (by if decision), decided_at: (at if decision))
    self.status = effective_status
    self
  end

  private

  def effective_status
    return "excluded" if reviewed_status == "excluded" || decision == "excluded"

    decision == "approved" && reviewed_status == "manual_review" ? "approved" : reviewed_status
  end
end
