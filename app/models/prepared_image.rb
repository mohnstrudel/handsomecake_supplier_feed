# One image of a prepared product's gallery with the outcome of its content
# review. Only "approved" images are ever shown, uploaded or analysed.
#
# reviewed_status is what the content review found, status is what counts.
# They differ only through a person's decision, and a decision has limits:
# a person may leave any image out, and may approve an image the review
# could not decide about, unless the doubt is that it may show a minor in a
# sexualised way: such an image can only be left out. What the review
# excluded stays excluded. Check constraints in the database say the same.
class PreparedImage < ApplicationRecord
  STATUSES = ImageReview::STATUSES
  DECISIONS = %w[approved excluded].freeze
  # Reasons of the content review no person can settle by approving the
  # image: the doubt that it may show a minor in a sexualised way, and the
  # rule itself when a model named it without a clear verdict.
  NEVER_APPROVED = %w[possible_minor sexualised_minor].freeze

  belongs_to :prepared_product, inverse_of: :images
  belongs_to :product_image
  belongs_to :image_review, optional: true

  validates :status, :reviewed_status, inclusion: { in: STATUSES }
  validates :decision, inclusion: { in: DECISIONS }, allow_nil: true
  validates :product_image_id, uniqueness: { scope: :prepared_product_id }
  validates :sha256, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true

  scope :approved, -> { where(status: "approved") }

  STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

  # The small image of each of these prepared products: { prepared product
  # ID => URL } of its first approved image, as the "Prepared data" tab
  # shows it, the supplier's thumbnail where there is one, else the
  # original file. An image that is not approved is never chosen, so a
  # product without an approved one is not in the answer. One query,
  # whatever the number of products: the list of prepared products in the
  # admin interface and the daily report read it.
  def self.first_approved_urls(prepared_ids)
    approved.where(prepared_product_id: prepared_ids).joins(:product_image)
            .order(:prepared_product_id, :position, :id)
            .pluck(:prepared_product_id, "product_images.thumbnail_url", "product_images.original_url")
            .each_with_object({}) { |(id, thumbnail, original), urls| urls[id] ||= thumbnail.presence || original }
  end

  def self.decision_allowed?(decision, reviewed_status, reasons = [])
    case decision
    when nil, "excluded" then true
    when "approved" then reviewed_status == "manual_review" && (Array(reasons) & NEVER_APPROVED).empty?
    else false
    end
  end

  def decision_allowed?(decision) = self.class.decision_allowed?(decision, reviewed_status, reasons)

  # Why a person cannot approve the image, as a sentence; nil when they can.
  def approval_refusal
    return "The content review excluded this image; it cannot be approved." if reviewed_status == "excluded"
    return "This image may show a minor in a sexualised way; it can only be left out." if (Array(reasons) & NEVER_APPROVED).any?

    "Only an image the content review could not decide about can be approved." unless reviewed_status == "manual_review"
  end

  # Takes over what the content review found for the file with this hash. A
  # person's decision stays while it is about the same file and the review
  # still leaves room for it, and so does the visual fingerprint
  # (visual_hash, Images::Fingerprint): it is of the file, and goes with it.
  # origin_hash: the hash the origin stated for that file, where this
  # review knows it (Images::ReviewedFile). The hash the row has stays
  # while the file is the same: a later answer names nothing better than
  # the response the verdict was taken from. reviewed_url: the address the
  # image has now.
  #
  # This is for a verdict of a review. A verdict that stands as it was is
  # not recorded again (Imports::Steps::ReviewImages): the content review
  # decides there what a run may replace (Ai::Tasks::ReviewGallery).
  def record_review(sha256:, status:, reasons:, note:, image_review:, origin_hash: nil, reviewed_url: nil)
    same = self.sha256.present? && self.sha256 == sha256
    kept = decision if decision && same && self.class.decision_allowed?(decision, status, reasons)
    self.visual_hash = nil unless same
    self.origin_hash = (self.origin_hash if same).presence || origin_hash.presence
    self.reviewed_url = reviewed_url if reviewed_url.present?
    assign_attributes(sha256: sha256, reviewed_status: status, reasons: reasons, note: note, image_review: image_review)
    assign_attributes(decision: nil, decided_by: nil, decided_at: nil) unless kept
    self.status = effective_status
    self
  end

  # The image as the content review and a person left it, for a task that
  # shows a model the approved images (Ai::Photos): the analysis, and the
  # description where its text sends photos.
  def verdict
    Ai::Tasks::ReviewGallery::Verdict.new(
      image: product_image, sha256: sha256, status: status, reasons: reasons, note: note, basis: nil, decided_by: nil, source: :stored,
      origin_hash: origin_hash
    )
  end

  # A person's decision; nil takes it back.
  def decide(decision, by:, at: Time.current)
    raise ArgumentError, (approval_refusal || "Unknown decision.") unless decision_allowed?(decision)

    assign_attributes(decision: decision, decided_by: (by if decision), decided_at: (at if decision))
    self.status = effective_status
    self
  end

  private

  def effective_status
    return "excluded" if reviewed_status == "excluded" || decision == "excluded"

    decision == "approved" && decision_allowed?("approved") ? "approved" : reviewed_status
  end
end
