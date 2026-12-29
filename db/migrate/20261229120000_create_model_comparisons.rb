# What a model said of a product of the shop and a listing beside it on the
# page "Shop inventory" (#165; docs/AI.md, "The statue comparison").
#
# * model_comparison_runs: one row per run a person started, kept.
# * model_comparisons: one row per question that was answered, or could not
#   be asked, with what it was asked about: the titles, the addresses of the
#   pictures and the versions. Rows are only added; a row counts while the
#   product and the listing are what it was asked about (asked_digest).
# * held_back_pictures: the pictures the content review did not approve on
#   the way, by their address, so that the page does not show them.
#
# Nothing is filled here: ModelComparisonJob does that.
class CreateModelComparisons < ActiveRecord::Migration[8.1]
  def change
    create_table :model_comparison_runs do |t|
      t.string :requested_by, null: false
      t.string :state, null: false, default: "asking"
      # How many slices of the job took it up: each does so once.
      t.integer :slices, null: false, default: 0
      # How many questions there were when it was asked for.
      t.integer :questions_count, null: false
      # The products it set out to ask about, once per try.
      t.string :tried, array: true, null: false, default: []
      # { a product it has no answer for => why }.
      t.jsonb :failures, null: false, default: {}
      # { what does not answer => for how many products in a row }.
      t.jsonb :in_a_row, null: false, default: {}
      # The last sign of life of its job.
      t.datetime :worked_at
      t.datetime :finished_at
      # Why it ended before every question was asked, and who stopped it where a person did.
      t.string :ended, limit: 500
      t.string :stopped_by
      t.string :error_class
      t.timestamps

      t.index :state, unique: true, where: "state = 'asking'", name: "index_model_comparison_runs_one_open"
      t.check_constraint "state IN ('asking', 'complete', 'ended')", name: "model_comparison_runs_state_known"
      t.check_constraint "(state = 'ended') = (ended IS NOT NULL)", name: "model_comparison_runs_ended_says_why"
      t.check_constraint "(state = 'asking') = (finished_at IS NULL)", name: "model_comparison_runs_finished_has_its_time"
    end

    create_table :model_comparisons do |t|
      t.references :model_comparison_run, null: false, foreign_key: true
      t.references :supplier, null: false, index: false, foreign_key: true
      t.string :shopify_product_id, null: false
      t.string :external_id, null: false
      # What it was asked about.
      t.string :product_title, null: false
      t.string :card_title, null: false
      t.string :product_pictures, array: true, null: false
      t.string :card_picture, null: false
      t.string :model, null: false
      t.string :prompt_version, null: false
      t.string :rules_version, null: false
      t.string :asked_digest, null: false
      # What came of it.
      t.string :result, null: false
      t.string :same_statue
      t.integer :likelihood
      t.jsonb :differences, null: false, default: []
      # Which of the product's pictures the model was shown.
      t.string :shown_pictures, array: true, null: false, default: []
      t.datetime :created_at, null: false

      t.index :asked_digest, unique: true, name: "index_model_comparisons_once_per_question"
      t.index %i[supplier_id external_id], name: "index_model_comparisons_on_listing"
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "model_comparisons_product_is_a_product"
      t.check_constraint "asked_digest ~ '^[0-9a-f]{64}$'", name: "model_comparisons_digest_is_one"
      t.check_constraint "result IN ('answered', 'refused', 'unusable', 'held_back', 'unavailable')", name: "model_comparisons_result_known"
      t.check_constraint "(result = 'answered') = (same_statue IS NOT NULL AND likelihood IS NOT NULL)", name: "model_comparisons_answered_has_its_answer"
      t.check_constraint "same_statue IN ('yes', 'no', 'unsure')", name: "model_comparisons_same_statue_known"
      t.check_constraint "likelihood BETWEEN 0 AND 100", name: "model_comparisons_likelihood_is_one"
    end

    create_table :held_back_pictures do |t|
      t.string :url, null: false
      t.string :status, null: false
      t.timestamps

      t.index :url, unique: true
      t.check_constraint "status IN ('manual_review', 'excluded')", name: "held_back_pictures_status_known"
    end
  end
end
