# The first line of the shop's own inventory export as a person pasted it
# (#51; docs/SHOPIFY.md, "The stock file"): the names of its columns, who
# and when. The stock file is written with these spellings
# (InventoryFiles::Header). A setting of the file and not one of the page
# "Settings": rows are only added, the latest holds, and a file keeps the one
# it was made with. Written by InventoryFiles::Maker alone. No row of data is
# ever in it.
class InventoryHeader < ApplicationRecord
  validates :saved_by, presence: true

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "The columns a file was made with are kept for good." }

  delegate :columns, :left_out, to: :header

  def self.current = order(id: :desc).first

  def readonly? = persisted?

  private

  def header = @header ||= InventoryFiles::Header.new(names: names)
end
