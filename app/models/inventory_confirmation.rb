# A person looked at what the code cannot decide before a file for
# Shopify's inventory import is made (#51; docs/SHOPIFY.md, "The stock
# file"):
#
#   listings  listings of the supplier's catalogue whose studio cannot be
#             read (OlderProducts::Classes#unreadable): any of them may be a
#             product the class "no longer listed" has
#   units     units of StoreMate's export that name no product of the shop,
#             and rows of it that could not be read: they may be units of a
#             product the file sets to 0. Looked at page by page
#   products  the products of the class "no longer listed"
#   sales     that no sale is open, where StoreMate's second file is empty
#
# Rows are only added and never changed; #shown is what the page showed. What
# is there now and was not shown is open (.open): for the units over all
# rows, a page being a row; for the others in the latest row, which has all
# there was. An entry whose text changed is another one, and so is a purchase
# with more units than were shown.
class InventoryConfirmation < ApplicationRecord
  KINDS = %w[listings units products sales].freeze
  # How many units without a product a page shows, and so a row can have.
  PAGE = 50

  validates :kind, inclusion: { in: KINDS }
  validates :confirmed_by, presence: true

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "What a person confirmed is kept for good." }

  def readonly? = persisted?

  def self.latest(kind) = where(kind: kind).order(id: :desc).first

  # What nobody has looked at of what is there now ([ { "id", … } ]).
  def self.open(kind, now)
    return [] if now.empty?

    rows = kind == "units" ? where(kind: kind) : [ latest(kind) ].compact
    seen = rows.flat_map(&:shown).group_by { |entry| entry["id"] }
    now.reject { |entry| seen.fetch(entry["id"], []).any? { |before| covers?(before, entry) } }
  end

  def self.covers?(before, entry)
    return false unless before.except("units") == entry.except("units")

    was, is = before["units"], entry["units"]
    was == is || (was.present? && is.present? && was > is)
  end
  private_class_method :covers?
end
