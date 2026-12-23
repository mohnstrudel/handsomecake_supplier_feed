# One purchase of an uploaded export of StoreMate (StoremateUpload): what
# is kept of its row, and nothing of a customer (#107; docs/SHOPIFY.md,
# "StoreMate's export"). It is a statement of the file, not a purchase that
# counts: those are in Purchase.
#
# units: [ { "warehouse", "linked", "closed", "count" } ], how many units
# stand in a warehouse, with a sale linked to them or without, and whether
# that sale is cancelled or refunded.
#
# Never changed once written; deleted with its upload's rows.
class StorematePurchase < ApplicationRecord
  belongs_to :upload, class_name: "StoremateUpload", foreign_key: :storemate_upload_id, inverse_of: :purchases

  def readonly? = persisted?
end
