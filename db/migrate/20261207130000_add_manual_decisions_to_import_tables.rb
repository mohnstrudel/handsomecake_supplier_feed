# What a person decides about a prepared product, kept apart from what the
# steps found: a hold, a request for a review, the review reasons that were
# accepted, a decision about an image the content review left open, and a
# log of all of it.
class AddManualDecisionsToImportTables < ActiveRecord::Migration[8.1]
  def change
    change_table :prepared_products, bulk: true do |t|
      # paused: no run works on the product until it is resumed.
      # excluded: a person ruled the product out.
      t.string :hold
      t.text :hold_note
      # A person asked for a review; stays until a review is finished.
      t.text :review_note
      # Review reasons a person accepted: [{ code, step, detail, by, at }]
      t.jsonb :acknowledged_reasons, null: false, default: []
      # A preparation was asked for in the admin interface and has not ended.
      t.datetime :run_requested_at
    end
    add_check_constraint :prepared_products, "hold IS NULL OR hold IN ('paused', 'excluded')", name: "prepared_products_hold_known"

    change_table :prepared_images, bulk: true do |t|
      # What the content review found. "status" is what counts: the review's
      # verdict, or a person's decision where the review leaves room for one.
      t.string :reviewed_status, null: false, default: "manual_review"
      t.string :decision
      t.string :decided_by
      t.datetime :decided_at
    end
    reversible do |direction|
      direction.up { execute "UPDATE prepared_images SET reviewed_status = status" }
    end
    add_check_constraint :prepared_images, "reviewed_status IN ('approved', 'manual_review', 'excluded')", name: "prepared_images_reviewed_status_known"
    add_check_constraint :prepared_images, "decision IS NULL OR decision IN ('approved', 'excluded')", name: "prepared_images_decision_known"
    # An image counts as approved because the review approved it, or because
    # the review could not decide and a person did. No other way exists: an
    # image the review excluded cannot be approved by changing a status.
    add_check_constraint(
      :prepared_images,
      "status <> 'approved' OR reviewed_status = 'approved' OR (reviewed_status = 'manual_review' AND decision = 'approved')",
      name: "prepared_images_approval_has_a_basis"
    )
    # An image that may show a minor in a sexualised way never counts as
    # approved, whoever says so.
    add_check_constraint(
      :prepared_images,
      "status <> 'approved' OR NOT (reasons @> '[\"possible_minor\"]'::jsonb OR reasons @> '[\"sexualised_minor\"]'::jsonb)",
      name: "prepared_images_no_approval_of_a_possible_minor"
    )

    create_table :import_decisions do |t|
      t.references :prepared_product, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :action, null: false
      # The administrator's e-mail address at the time: the entry outlives the account.
      t.string :decided_by, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
    end
    add_index :import_decisions, %i[prepared_product_id id]
  end
end
