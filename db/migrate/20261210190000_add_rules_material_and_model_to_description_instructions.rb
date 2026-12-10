# What a person may set in the description instructions since the owner
# asked for it (2026-12-10, #42): what the text may draw on (the first rule,
# one of two sentences in the code), the further rules, whether the product
# block carries the material, and the model that writes the description and
# its translations. A row saved before has none of them and reads as the
# built-in value of each, with the model as configured (AI_CONTENT_MODEL):
# no row is changed. A row "built_in" carries none either. The bounds are
# those of Ai::Prompts::ProductCopy; a missing value passes every check.
class AddRulesMaterialAndModelToDescriptionInstructions < ActiveRecord::Migration[8.1]
  def change
    add_column :description_instructions, :draws_on, :string
    # A rule to a line, without the "- " it is sent with.
    add_column :description_instructions, :rules, :text
    add_column :description_instructions, :material_in_data, :boolean
    # The model a person chose; none means as configured.
    add_column :description_instructions, :model, :string

    add_check_constraint :description_instructions, "draws_on IN ('data', 'data_and_character')", name: "description_instructions_draws_on_known"
    # At most 12 rules of at most 250 characters each.
    add_check_constraint :description_instructions, "char_length(rules) - char_length(replace(rules, E'\\n', '')) < 12 AND rules !~ '[^\\n]{251}'",
                         name: "description_instructions_rules_fit"
    add_check_constraint :description_instructions, "model ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,99}$'", name: "description_instructions_model_named"
    add_check_constraint :description_instructions, "action <> 'built_in' OR num_nonnulls(draws_on, rules, material_in_data, model) = 0",
                         name: "description_instructions_built_in_bare"
  end
end
