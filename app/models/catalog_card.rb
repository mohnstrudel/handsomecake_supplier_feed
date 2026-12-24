# What a card of the supplier's catalogue pages showed, as a catalogue walk
# read it (#114, part 2; docs/ARCHITECTURE.md, "The catalogue walk"): one row
# per listing of the supplier, written by Synchronization::CatalogueWalk and
# by nothing else, never deleted. created_at is when a walk first kept it.
#
# A card is no product: there is no key to products and none from it, and
# Product has no association. It is in no feed, no API answer, no MCP tool, no
# preparation and no count of "new". It carries no price (the card's price is
# the deposit, rule 4) and no number of units.
#
#   kind    pre_order, in_stock or nil: the title's marker, where the card's
#           category confirms it. What kind of listing it is.
#   button  add_to_cart (can be bought), out_of_stock (sold out),
#           choose_options (the card does not say: it depends on the option)
#           or nil. Nothing writes stock from it.
class CatalogCard < ApplicationRecord
  KINDS = %w[pre_order in_stock].freeze
  BUTTONS = %w[add_to_cart choose_options out_of_stock].freeze

  belongs_to :supplier
  belongs_to :first_seen_walk, class_name: "CatalogWalk"
  belongs_to :last_seen_walk, class_name: "CatalogWalk"
  belongs_to :last_complete_walk, class_name: "CatalogWalk", optional: true

  validates :external_id, :last_seen_at, presence: true
  validates :kind, inclusion: { in: KINDS }, allow_nil: true
  validates :button, inclusion: { in: BUTTONS }, allow_nil: true

  # Listed: a complete walk of the last 30 days saw the card.
  scope :listed, ->(now = Time.current) { where(last_complete_walk_id: CatalogWalk.current(now).select(:id)) }
  scope :seen_by, ->(walk) { where(last_seen_walk_id: walk.id) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A card of the catalogue is kept for good." }

  def sold_out? = button == "out_of_stock"
  def buyable? = button == "add_to_cart"

  # Whether the supplier's catalogue no longer shows a listing:
  #   nil    cannot be said
  #   false  one of the two walks of the basis, or a walk since, saw its card
  #   true   it was on the catalogue before the basis began, and neither of
  #          the two walks nor anything since saw it
  # What follows from true may be a stock of 0, so in doubt the answer is
  # nil. It is nil
  #   * without an ID;
  #   * without a basis: two complete walks of the last 30 days that began at
  #     the same address, were told how many listings there are and kept
  #     every card they read (CatalogWalk.absence_basis); an open, blocked or
  #     stopped walk says nothing;
  #   * where nothing shows that the listing was published before the older
  #     of the two walks began. A listing published since is on no card yet,
  #     or on one walk's only, and that is what "new" looks like. Evidence is
  #     a card of it an earlier walk kept, or known_since: a moment the
  #     caller knows the listing was published at, such as first_seen_at of
  #     the app's own row or the day a product of the shop was made from it.
  #     The ID is no evidence: the supplier gives a listing its ID when it
  #     creates it, which may be long before it publishes it, so a low ID
  #     among the cards says only when the listing was begun.
  # The answer is of the walks: a listing published again since the latest
  # one is still "true" until a walk sees it. It marks nothing as gone: that
  # stays NOT_FOUND_THRESHOLD answers for the product's own page (rule 9).
  def self.absent?(supplier, external_id, known_since: nil, now: Time.current)
    id = external_id.to_s.strip
    return nil if id.empty?

    basis = CatalogWalk.absence_basis(supplier, now: now)
    return nil if basis.nil?

    card = find_by(supplier_id: supplier.id, external_id: id)
    return false if card && card.last_seen_at >= basis.started_at

    known = [ card&.created_at, known_since ].compact.min
    known.present? && known < basis.started_at ? true : nil
  end
end
