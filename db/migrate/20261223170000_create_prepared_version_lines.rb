# What the letters of a product's variants stand for (owner, 2026-12-23,
# #117: "bei A/B/C immer in der Beschreibung dazu schreiben, um wen es sich
# handelt"; docs/IMPORT.md, "What the letters stand for"): one row per
# prepared product and label, apart from the description a person edits, so
# that neither overwrites the other.
#
# label: what the line explains, "A", "B" or "Combo" today. It is a short
# text and no single letter, so that a later line may explain an edition.
# text: the line as the shop shows it after the label, at most 80
# characters; null where nothing says what the label stands for.
# translations: the text per language, for the pull request that translates
# the lines; nothing writes it yet. source: where code took the text from.
# details: the option, the value and the lines of the description it read.
# field_origins, locked_fields: as for every prepared field (PreparedFields).
class CreatePreparedVersionLines < ActiveRecord::Migration[8.1]
  def change
    create_table :prepared_version_lines do |t|
      t.references :prepared_product, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :label, null: false
      t.string :text
      t.jsonb :translations
      t.string :source
      t.jsonb :details, null: false, default: {}
      t.jsonb :field_origins, null: false, default: {}
      t.string :locked_fields, array: true, null: false, default: []
      t.timestamps
    end

    add_index :prepared_version_lines, %i[prepared_product_id label], unique: true, name: "index_prepared_version_lines_on_product_and_label"
    add_check_constraint :prepared_version_lines, "char_length(label) BETWEEN 1 AND 40 AND label = btrim(label)", name: "prepared_version_lines_label_is_a_short_text"
    add_check_constraint :prepared_version_lines, "text IS NULL OR char_length(text) BETWEEN 1 AND 80", name: "prepared_version_lines_text_is_a_short_line"
    add_check_constraint :prepared_version_lines, "source IS NULL OR source IN ('option', 'description', 'photos', 'letters')", name: "prepared_version_lines_source_known"
  end
end
