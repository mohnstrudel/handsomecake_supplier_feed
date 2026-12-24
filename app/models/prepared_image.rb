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
  # What the row knows of the file its verdict is of, beyond its bytes
  # (#120; Images::ReviewedFile): the hash the origin stated for it, the
  # address it was at, and the hash the listing stated for it then.
  FACTS = %w[origin_hash reviewed_url listed_hash].freeze

  belongs_to :prepared_product, inverse_of: :images
  belongs_to :product_image
  belongs_to :image_review, optional: true

  validates :status, :reviewed_status, inclusion: { in: STATUSES }
  validates :decision, inclusion: { in: DECISIONS }, allow_nil: true
  validates :product_image_id, uniqueness: { scope: :prepared_product_id }
  validates :sha256, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true

  scope :approved, -> { where(status: "approved") }

  before_save :bind_facts

  # The facts count only for the file they were written for (seen_sha256):
  # a writer that does not know them leaves them beside another sha256, and
  # they are nothing then.
  FACTS.each { |fact| define_method(fact) { super() if facts_hold? } }

  def facts_hold? = self[:seen_sha256] == self[:sha256]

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
  # review had a response for it (Images::ReviewedFile): the response
  # delivered the very bytes, or other bytes under the hash the row keeps.
  # Without one the row's own stays while the file is the same and at the
  # same address: a hash speaks of the file at one address.
  # reviewed_url, listed_hash: the address the image has now, and the hash
  # the listing states for it now (none is a statement too); without an
  # address the row's own two stay while the file is the same.
  #
  # This is for a verdict of a review. A verdict that stands as it was is
  # not recorded again (Imports::Steps::ReviewImages): the content review
  # decides there what a run may replace (Ai::Tasks::ReviewGallery).
  def record_review(sha256:, status:, reasons:, note:, image_review:, origin_hash: nil, reviewed_url: nil, listed_hash: nil)
    same = self.sha256.present? && self.sha256 == sha256
    kept = decision if decision && same && self.class.decision_allowed?(decision, status, reasons)
    self.visual_hash = nil unless same
    reviewed_url, listed_hash = self.reviewed_url, self.listed_hash if reviewed_url.blank? && same
    know(sha256, origin_hash: origin_hash.presence || (stated_at(reviewed_url) if same), reviewed_url: reviewed_url, listed_hash: listed_hash)
    assign_attributes(sha256: sha256, reviewed_status: status, reasons: reasons, note: note, image_review: image_review)
    assign_attributes(decision: nil, decided_by: nil, decided_at: nil) unless kept
    self.status = effective_status
    self
  end

  # The reviewed file was seen again, and its verdict stands as it is: the
  # address it arrived at, and the hashes stated for it there. A later
  # file at that address is told by them (Images::ReviewedFile).
  def seen_at(reviewed_url:, origin_hash:, listed_hash:)
    know(sha256, origin_hash: origin_hash.presence || stated_at(reviewed_url), reviewed_url: reviewed_url, listed_hash: listed_hash)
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

  # The origin's hash the row keeps, where it was stated at this address.
  # Carried to another one, it would prove the next file there another
  # picture (Images::ReviewedFile.another?).
  def stated_at(url) = (origin_hash if reviewed_url == url)

  def know(sha256, origin_hash:, reviewed_url:, listed_hash:)
    assign_attributes(origin_hash: origin_hash.presence, reviewed_url: reviewed_url.presence, listed_hash: listed_hash.presence, seen_sha256: sha256)
  end

  # A fact written any other way is of the file the row names now, and
  # what the row knew of another file goes with it.
  def bind_facts
    return unless (changed & FACTS).any? && !will_save_change_to_seen_sha256?

    (FACTS - changed).each { |fact| self[fact] = nil } unless facts_hold?
    self.seen_sha256 = sha256
  end

  def effective_status
    return "excluded" if reviewed_status == "excluded" || decision == "excluded"

    decision == "approved" && decision_allowed?("approved") ? "approved" : reviewed_status
  end
end
