# What a card of the supplier's catalogue pages showed, as a catalogue walk
# read it (#114, part 2; docs/ARCHITECTURE.md, "The catalogue walk"): one row
# per listing of the supplier, written by Synchronization::CatalogueWalk and
# by nothing else, never deleted.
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

  validates :external_id, :url, :last_seen_at, presence: true
  validates :kind, inclusion: { in: KINDS }, allow_nil: true
  validates :button, inclusion: { in: BUTTONS }, allow_nil: true

  # Listed: a complete walk of the last 30 days saw the card.
  scope :listed, ->(now = Time.current) { where(last_complete_walk_id: CatalogWalk.current(now).select(:id)) }
  scope :seen_by, ->(walk) { where(last_seen_walk_id: walk.id) }

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A card of the catalogue is kept for good." }

  def sold_out? = button == "out_of_stock"
  def buyable? = button == "add_to_cart"

  # Whether the supplier's catalogue no longer shows a listing:
  #   nil    cannot be said: there are not two complete walks of the last 30
  #          days (an open, blocked or stopped walk says nothing)
  #   false  one of the two, or a walk since, saw its card
  #   true   neither of the two nor anything since saw it
  # It marks nothing as gone: that stays NOT_FOUND_THRESHOLD answers for the
  # product's own page (rule 9).
  def self.absent?(supplier, external_id, now: Time.current)
    basis = CatalogWalk.absence_basis(supplier, now: now)
    return nil if basis.nil?

    !where(supplier_id: supplier.id, external_id: external_id.to_s).exists?(last_seen_at: basis.started_at..)
  end
end
