# Products the shop has and the lines of their letters (#117, part 4;
# docs/IMPORT.md, "Products the shop has").
#
# version_lines_release: a person's word that exactly these lines may be
# added to the description the shop has, with who, when, the shop's product
# and the lines themselves; NULL while nobody released any.
#
# version_photos_asked_at: a person asked that the photos are looked at for
# the letters of a product the shop has. The step "version_lines" asks once
# and empties it.
#
# Both are empty for every product after the deploy: nothing is due, and
# nothing in the shop changes.
class AddVersionLineReleaseToPreparedProducts < ActiveRecord::Migration[8.1]
  def change
    add_column :prepared_products, :version_lines_release, :jsonb
    add_column :prepared_products, :version_photos_asked_at, :datetime
    add_check_constraint :prepared_products, "version_lines_release IS NULL OR jsonb_typeof(version_lines_release) = 'object'", name: "prepared_products_version_lines_release_is_an_object"
  end
end
