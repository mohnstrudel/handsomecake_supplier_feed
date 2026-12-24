# One line of a file for Shopify's inventory import (InventoryFile; #51):
# a variant, what the shop had on hand and what the file says it has, with
# the numbers that came from. What the line said is never changed; the check
# after an import (InventoryFiles::Check) notes what the shop has:
#
#   as_said      the number of the file, and as much available as follows
#   not_changed  the number from before: not imported yet, or refused
#   other        neither of the two
#   gone         the shop no longer has the variant
class InventoryFileRow < ApplicationRecord
  OUTCOMES = %w[as_said not_changed other gone].freeze

  belongs_to :file, class_name: "InventoryFile", foreign_key: :inventory_file_id, inverse_of: :rows

  attr_readonly :inventory_file_id, :shopify_product_id, :shopify_variant_id, :handle, :product_title, :options, :sku, :free_units, :available, :committed,
                :unavailable, :on_hand_current, :on_hand_new

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "What a file said is kept for good." }

  # What can be sold once the file is imported, as long as nobody orders in between.
  def available_new = on_hand_new - committed - unavailable

  def option_values
    values = options.filter_map { |option| option["value"] }
    values.join(" / ") unless values == [ "Default Title" ] || values.empty?
  end
end
