# Whether the description's request shows the model the product's photos
# (owner, 2026-12-11, #44): a part of the wording a person switches on, like
# the material. A row saved before has none and reads as off, the built-in
# value: no row is changed. The way back to the built-in text carries none
# either, so the check that says so takes the new column in.
class AddPhotosInDataToDescriptionInstructions < ActiveRecord::Migration[8.1]
  def change
    add_column :description_instructions, :photos_in_data, :boolean

    remove_check_constraint :description_instructions, "action <> 'built_in' OR num_nonnulls(draws_on, rules, material_in_data, model) = 0",
                            name: "description_instructions_built_in_bare"
    add_check_constraint :description_instructions, "action <> 'built_in' OR num_nonnulls(draws_on, rules, material_in_data, model, photos_in_data) = 0",
                         name: "description_instructions_built_in_bare"
  end
end
