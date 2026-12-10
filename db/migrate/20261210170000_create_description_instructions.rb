# The instructions for product descriptions as a person worded them on the
# admin page (owner, 2026-12-10; docs/AI.md, "The description prompt"). Rows
# are only ever added; the latest says which text the next description is
# written with. A row "saved" or "reused" carries a whole wording; a row
# "built_in" carries none and means the text in the code. The bounds are
# those of Ai::Prompts::ProductCopy.
class CreateDescriptionInstructions < ActiveRecord::Migration[8.1]
  TEXTS = %w[audience heading_guidance paragraph_guidance features_guidance].freeze
  NUMBERS = %w[heading_max_characters paragraph_min_words paragraph_max_words max_features].freeze

  def change
    create_table :description_instructions do |t|
      t.string :action, null: false
      TEXTS.each { |name| t.text name }
      NUMBERS.each { |name| t.integer name }
      # An earlier row whose wording was used again.
      t.references :reused_from, foreign_key: { to_table: :description_instructions }, index: false
      # The e-mail address of the administrator who saved it.
      t.string :saved_by, null: false
      t.datetime :created_at, null: false

      t.check_constraint "action IN ('saved', 'reused', 'built_in')", name: "description_instructions_action_known"
      t.check_constraint "CASE WHEN action = 'built_in' THEN num_nonnulls(#{(TEXTS + NUMBERS).join(', ')}) = 0 " \
                         "ELSE num_nulls(#{(TEXTS + NUMBERS).join(', ')}) = 0 END", name: "description_instructions_wording_whole"
      t.check_constraint "(action = 'reused') = (reused_from_id IS NOT NULL)", name: "description_instructions_reused_says_from"
      t.check_constraint TEXTS.map { |name| "(#{name} ~ '\\S' AND char_length(#{name}) <= 1000)" }.join(" AND "), name: "description_instructions_texts_fit"
      t.check_constraint "heading_max_characters BETWEEN 20 AND 120", name: "description_instructions_heading_fits"
      t.check_constraint "paragraph_min_words BETWEEN 20 AND 200 AND paragraph_max_words BETWEEN 20 AND 200 " \
                         "AND paragraph_max_words - paragraph_min_words >= 10", name: "description_instructions_words_fit"
      t.check_constraint "max_features BETWEEN 1 AND 10", name: "description_instructions_features_fit"
    end
  end
end
