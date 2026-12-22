# Whether the units in one of StoreMate's warehouses count as the owner's
# stock while no sale is linked to them (#107; docs/SHOPIFY.md, "StoreMate's
# export"): a decision a person saves per warehouse name. The export names a
# warehouse by its text only, so a renamed one is a new one: without a
# decision it counts nothing, and an upload that names it is not confirmed.
class StoremateWarehouse < ApplicationRecord
  NAME_LIMIT = 100
  # The two warehouses whose units are gone or a customer's already (owner,
  # 2026-12-22): the page preselects "left out" for them. A saved decision
  # is needed for them all the same.
  LEFT_OUT = [ "An Kunden verschickt & archiviert", "Waiting for Payment" ].freeze

  validates :name, presence: true, uniqueness: true, length: { maximum: NAME_LIMIT }
  validates :counts, inclusion: { in: [ true, false ] }
  validates :decided_by, presence: true

  # { name => whether it counts }
  def self.decisions = pluck(:name, :counts).to_h
end
