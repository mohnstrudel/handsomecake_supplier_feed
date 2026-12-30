# One purchase of an uploaded export of StoreMate, or of a reading of its
# API (StoremateUpload): what is kept of it, and nothing of a customer (#107,
# #21; docs/SHOPIFY.md, "StoreMate's export", "StoreMate over its API"). It is
# a statement of StoreMate, not a purchase that counts: those are in Purchase.
#
# units: [ { "warehouse", "linked", "closed", "count" } ], how many units
# stand in a warehouse, with a sale linked to them or without, and whether
# that sale is cancelled or refunded; with "warehouse_id" from the API.
# amount less units_count: the units StoreMate lacks. paid: from the
# API alone, and only where there is a unit.
#
# Never changed once written; deleted with its upload's rows.
class StorematePurchase < ApplicationRecord
  belongs_to :upload, class_name: "StoremateUpload", foreign_key: :storemate_upload_id, inverse_of: :purchases

  def readonly? = persisted?

  # StoreMate has fewer units than were bought.
  def units_missing? = amount > units_count
end
