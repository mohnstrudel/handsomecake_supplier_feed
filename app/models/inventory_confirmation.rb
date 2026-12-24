# A person looked at what the code cannot assign before a file for
# Shopify's inventory import is made (#51; docs/SHOPIFY.md, "The stock
# file"):
#
#   listings  listings of the supplier's catalogue whose studio cannot be
#             read (OlderProducts::Classes#unreadable): any of them may be a
#             product the class "no longer listed" has
#   units     units of StoreMate's export that name no product of the shop,
#             and rows of it that could not be read: they may be units of a
#             product the file sets to 0
#
# Rows are only added. The latest of a kind holds as long as everything that
# is there now was there then: one more, or one that is another by now, ends
# it. The row itself is never changed.
class InventoryConfirmation < ApplicationRecord
  KINDS = %w[listings units].freeze

  validates :kind, inclusion: { in: KINDS }
  validates :confirmed_by, presence: true

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "What a person confirmed is kept for good." }

  def readonly? = persisted?

  def self.latest(kind) = where(kind: kind).order(id: :desc).first

  # The confirmation that covers what is there now ([ { "id", … } ]), or nil.
  def self.covering(kind, now) = latest(kind)&.then { |row| row if row.covers?(now) }

  def covers?(now) = (now - shown).empty?
end
