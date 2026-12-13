# A pre-order that returns in stock under a new URL joins its product
# (owner, 2026-12-13; issue #20).
#
# successor_candidates: one row per pair the rule found
# (Imports::Successors::Rule): prepared_product_id is the product of the
# shop, successor_id the prepared product of the new listing; product_id and
# former_product_id are the new and the old listing. basis is what the rule
# matched, evidence what the photos' fingerprints say
# (Imports::Successors::Evidence), answer the model's comparison where it was
# asked, reasons why the pair was not joined by itself. decided_by and
# decided_at say who joined or refused it, carried_by what a join rests on.
# A row is open until a person or the code decided; one the rule no longer
# names lapses. Nothing here is deleted but with its prepared products.
#
# prepared_products.hold gets "joined": the prepared product of a new
# listing that went into a product of the shop. Only an undo ends it.
#
# prepared_images.visual_hash: the visual fingerprint of the file with the
# row's sha256 (Images::Fingerprint), made by the content review from the
# file it fetched anyway, or by bin/rails imports:fingerprints. A hash of
# 64 bits and 48 numbers: no picture can be shown from it.
class CreateSuccessorCandidates < ActiveRecord::Migration[8.1]
  def change
    create_table :successor_candidates do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }
      t.references :successor, null: false, foreign_key: { to_table: :prepared_products, on_delete: :cascade }
      t.references :product, foreign_key: { on_delete: :nullify }
      t.references :former_product, foreign_key: { to_table: :products, on_delete: :nullify }
      t.string :status, null: false, default: "open"
      t.jsonb :basis, null: false, default: {}
      t.jsonb :evidence, null: false, default: {}
      t.jsonb :answer
      t.jsonb :reasons, null: false, default: []
      t.string :decided_by
      t.datetime :decided_at
      t.string :carried_by
      t.timestamps
    end
    add_index :successor_candidates, %i[prepared_product_id successor_id], unique: true, name: "index_successor_candidates_on_pair"
    # A new listing joins one product of the shop at most.
    add_index :successor_candidates, :successor_id, unique: true, where: "status = 'joined'", name: "index_successor_candidates_one_join"
    add_check_constraint :successor_candidates, "status IN ('open', 'joined', 'refused', 'lapsed')", name: "successor_candidates_status_known"
    add_check_constraint :successor_candidates, "prepared_product_id <> successor_id", name: "successor_candidates_two_products"
    # Who decided, exactly for a join and a refusal; what a join rests on, exactly for a join.
    add_check_constraint :successor_candidates,
                         "(decided_by IS NULL) = (decided_at IS NULL) AND (decided_by IS NOT NULL) = (status IN ('joined', 'refused'))",
                         name: "successor_candidates_decided_once"
    add_check_constraint :successor_candidates, "(carried_by IS NOT NULL) = (status = 'joined')", name: "successor_candidates_join_carried"
    add_check_constraint :successor_candidates, "carried_by IS NULL OR carried_by IN ('identical_photos', 'similar_photos', 'model', 'person')",
                         name: "successor_candidates_carried_by_known"
    add_check_constraint :successor_candidates,
                         "jsonb_typeof(basis) = 'object' AND jsonb_typeof(evidence) = 'object' AND jsonb_typeof(reasons) = 'array' " \
                         "AND (answer IS NULL OR jsonb_typeof(answer) = 'object')",
                         name: "successor_candidates_record_shapes"

    remove_check_constraint :prepared_products, "hold IS NULL OR hold IN ('paused', 'excluded')", name: "prepared_products_hold_known"
    add_check_constraint :prepared_products, "hold IS NULL OR hold IN ('paused', 'excluded', 'joined')", name: "prepared_products_hold_known"

    add_column :prepared_images, :visual_hash, :string
    # Whether another prepared product has a file (Imports::Successors::Evidence),
    # and a fingerprint to take over from a row with the same file.
    add_index :prepared_images, :sha256, where: "sha256 IS NOT NULL", name: "index_prepared_images_on_sha256"
  end
end
