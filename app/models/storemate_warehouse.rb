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

  # A name by its letters alone: "&" may arrive as "&amp;", and spaces and
  # capitals differ. For the preselection only; what is saved is exact.
  def self.letters(name) = name.gsub(/&amp;/i, "").gsub(/[^\p{L}]/, "").downcase

  validates :name, presence: true, uniqueness: true, length: { maximum: NAME_LIMIT }
  validates :counts, inclusion: { in: [ true, false ] }
  validates :decided_by, presence: true

  # { name => whether it counts }
  def self.decisions = pluck(:name, :counts).to_h

  # The names a decision can be about: those of the uploads that are kept,
  # and those decided before; not those only a reading of the API has (#21).
  def self.known_names
    pluck(:name) | StorematePurchase.where(upload: StoremateUpload.uploaded).joins("CROSS JOIN LATERAL jsonb_array_elements(units) AS entry").distinct.pluck(Arel.sql("entry->>'warehouse'"))
  end

  # Saves what a person chose ({ name => "true" or "false" }). Returns the
  # decisions that are new or changed; a name no upload has, and a name
  # without a choice, are left out.
  def self.decide!(choices, by:)
    chosen = choices.slice(*known_names).select { |_, counts| %w[true false].include?(counts) }
    transaction do
      chosen.filter_map do |name, counts|
        warehouse = find_or_initialize_by(name: name)
        warehouse.counts = counts == "true"
        next unless warehouse.changed?

        warehouse.update!(decided_by: by)
        warehouse
      end
    end
  end

  # What the page preselects for a name without a decision, or nil where it
  # preselects nothing. first: nobody decided about any warehouse yet; then
  # every other one is one the owner knew when he said what counts.
  def self.preselected(name, first:)
    return false if LEFT_OUT.any? { |left_out| letters(left_out) == letters(name) }

    first ? true : nil
  end
end
