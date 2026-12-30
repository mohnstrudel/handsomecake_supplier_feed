# Whether the units in one of StoreMate's warehouses count as the owner's
# stock while no sale is linked to them (#107; docs/SHOPIFY.md, "StoreMate's
# export"): a decision a person saves. Without one a warehouse counts nothing.
#
# For an upload it is made by the name, all the export says: a renamed
# warehouse is a new one there. For a reading of the API (#21) it is made for
# StoreMate's number of the warehouse (warehouse_id), so that a new name
# changes nothing; name is then the one it had when it was decided about.
#
# A decision by name is taken over once for the warehouse that has exactly
# that name (.take_names_over!). While nobody decided for the warehouse itself
# (taken_over), it follows the decision by name.
class StoremateWarehouse < ApplicationRecord
  NAME_LIMIT = 100
  # The two warehouses whose units are gone or a customer's already (owner,
  # 2026-12-22): the page preselects "left out" for them. A saved decision
  # is needed for them all the same.
  LEFT_OUT = [ "An Kunden verschickt & archiviert", "Waiting for Payment" ].freeze
  CHOICES = %w[true false].freeze

  # A name by its letters alone: "&" may arrive as "&amp;", and spaces and
  # capitals differ. For the preselection only; what is saved is exact.
  def self.letters(name) = name.gsub(/&amp;/i, "").gsub(/[^\p{L}]/, "").downcase

  validates :name, presence: true, length: { maximum: NAME_LIMIT }
  validates :name, uniqueness: { conditions: -> { by_name } }, unless: :warehouse_id
  validates :warehouse_id, uniqueness: true, allow_nil: true
  validates :counts, inclusion: { in: [ true, false ] }
  validates :decided_by, presence: true

  scope :by_name, -> { where(warehouse_id: nil) }
  scope :by_number, -> { where.not(warehouse_id: nil) }

  # { name => whether it counts }, for the uploads.
  def self.decisions = by_name.pluck(:name, :counts).to_h

  # The names a decision can be about: those of the uploads that are kept,
  # and those decided before; not those only a reading of the API has (#21).
  def self.known_names = by_name.pluck(:name) | names_in(StoremateUpload.uploaded).map(&:last).uniq

  # [ [ number, name ] ] of the warehouses that hold a unit of these rows.
  def self.names_in(uploads)
    StorematePurchase.where(upload: uploads).joins("CROSS JOIN LATERAL jsonb_array_elements(units) AS entry").distinct
                     .pluck(Arel.sql("(entry->>'warehouse_id')::bigint"), Arel.sql("entry->>'warehouse'"))
  end

  # Saves what a person chose ({ name => "true" or "false" }). Returns the
  # decisions that are new or changed; a name no upload has, and a name
  # without a choice, are left out.
  def self.decide!(choices, by:)
    chosen = choices.slice(*known_names).select { |_, counts| CHOICES.include?(counts) }
    transaction do
      decided = chosen.filter_map do |name, counts|
        warehouse = by_name.find_or_initialize_by(name: name)
        warehouse.counts = counts == "true"
        next unless warehouse.changed?

        warehouse.update!(decided_by: by)
        by_number.where(taken_over: true, name: name).find_each { |following| following.update!(counts: warehouse.counts, decided_by: by) }
        warehouse
      end
      [ StoremateUpload.reading, StoremateUpload.waiting ].compact.each { |reading| take_names_over!(reading) } if decided.any?
      decided
    end
  end

  # The same for the warehouses of the readings ({ number => "true" or "false" }).
  def self.decide_numbers!(choices, by:, again: false)
    # Where a waiting reading has another name for one, the name in force is kept.
    names = [ StoremateUpload.waiting, StoremateUpload.reading ].compact.reduce({}) { |found, reading| found.merge(names_in(reading).to_h) }
    transaction do
      choices.filter_map do |number, counts|
        name = names[number.to_i] if CHOICES.include?(counts)
        next unless name

        warehouse = find_or_initialize_by(warehouse_id: number.to_i)
        warehouse.assign_attributes(name: name, counts: counts == "true", taken_over: false)
        next unless warehouse.changed?

        warehouse.update!(decided_by: by)
        warehouse
      end
    end
  # A reading took the decision by name over at the same moment: this one is the person's.
  rescue ActiveRecord::RecordNotUnique
    again ? raise : decide_numbers!(choices, by: by, again: true)
  end

  # Takes the decisions by name over for the warehouses of a reading nobody
  # decided about yet: by the exact name, once per name, and not where two
  # warehouses have it. One that was renamed stands for itself from then on.
  def self.take_names_over!(reading)
    named = names_in(reading)
    decided = by_number.index_by(&:warehouse_id)
    named.each { |number, name| decided[number]&.then { |warehouse| warehouse.update!(taken_over: false) if warehouse.taken_over && warehouse.name != name } }

    open = named.reject { |number, _| decided.key?(number) }.group_by(&:last).select { |_, warehouses| warehouses.one? }.keys
    open -= decided.values.map(&:name) + named.map(&:last).tally.select { |_, times| times > 1 }.keys
    taken = by_name.where(name: open).map do |decision|
      { warehouse_id: named.rassoc(decision.name).first, name: decision.name, counts: decision.counts, decided_by: decision.decided_by, taken_over: true }
    end
    # A person may decide for one of them at this moment: theirs stays.
    insert_all(taken, unique_by: :warehouse_id) if taken.any?
  end

  # What the page preselects for a name without a decision, or nil where it
  # preselects nothing. first: nobody decided about any warehouse yet; then
  # every other one is one the owner knew when he said what counts.
  # decisions: those by name, for a warehouse of a reading that has none of
  # its own (two have the name, or it was not read since): one that is left
  # out by its name is never preselected as counting.
  def self.preselected(name, first:, decisions: {})
    return false if decisions[name] == false || LEFT_OUT.any? { |left_out| letters(left_out) == letters(name) }

    first ? true : nil
  end
end
