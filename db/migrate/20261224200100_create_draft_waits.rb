# The distance of side products (#121; owner, 2026-12-23: "Und aus der
# Stau-Liste nichts veröffentlichen, das entscheide ich dann manuell";
# docs/IMPORT.md, "The distance of side products"): since when a side
# product waits for its turn.
#
# One row per prepared product, written by the scheduled run the first time
# it passes the product over for the distance and for nothing else
# (Imports::Automation::Drafts). Rows are only added: none is changed,
# deleted or opened again, so that the 14 days count from one moment and
# the run never takes a product up again that waited them out. A row goes
# only with its prepared product.
class CreateDraftWaits < ActiveRecord::Migration[8.1]
  def change
    create_table :draft_waits do |t|
      t.references :prepared_product, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      # The run that passed it over first.
      t.references :import_run, null: false, foreign_key: { on_delete: :restrict }
      t.datetime :waiting_since, null: false
      t.datetime :created_at, null: false
    end
  end
end
