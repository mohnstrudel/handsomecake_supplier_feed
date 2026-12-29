# A picture the content review did not approve when a product of the shop was
# to be compared with a listing (#165; docs/AI.md, "The statue comparison"):
# its stored address, of the shop's picture server or the supplier's, and what
# the review said (ImageReview::STATUSES but "approved"). The page "Shop
# inventory" shows it nowhere, and names the products of the shop that have
# one, so that a person looks at them there. No code decides anything by it.
#
# Written by OlderProducts::AskModel alone, as soon as a picture was reviewed
# (.note!): what the review approves is taken out.
class HeldBackPicture < ApplicationRecord
  STATUSES = (ImageReview::STATUSES - [ "approved" ]).freeze

  validates :url, presence: true
  validates :status, inclusion: { in: STATUSES }

  class << self
    # reviewed: { the address of a picture => its status after the review }.
    def note!(reviewed)
      held, approved = reviewed.partition { |_, status| STATUSES.include?(status) }
      where(url: approved.map(&:first)).delete_all if approved.any?
      upsert_all(held.map { |url, status| { url: url, status: status } }, unique_by: :url) if held.any?
    end

    # { an address => its status }
    def statuses = pluck(:url, :status).to_h

    # { the shop's ID of a product => the places of its pictures that are among them }
    def in_the_shop = ShopPicture.where(url: select(:url)).order(:position).pluck(:shopify_product_id, :position).group_by(&:first).transform_values { |rows| rows.map(&:last) }
  end
end
