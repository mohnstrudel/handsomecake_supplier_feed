# What the shop offers to refer to: its locations, sales channels, languages,
# metafield definitions, reference entries (franchise, studio, scale, …) and
# selling plan groups, as they were last read (docs/SHOPIFY.md). IDs of the
# shop are never constants in the code: they are read, stored here with the
# time, and read again before they are relied on.
class CreateShopReferences < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_references do |t|
      t.string :kind, null: false
      # For an entry: the type of its definition ("franchise"). Otherwise nil.
      t.string :reference_type
      t.string :shop_id, null: false
      t.string :handle
      t.string :name, null: false
      t.string :name_key, null: false
      t.jsonb :data, null: false, default: {}
      t.datetime :read_at, null: false
      t.timestamps
    end
    add_index :shop_references, :shop_id, unique: true
    add_index :shop_references, %i[kind reference_type name_key]
    add_check_constraint(
      :shop_references,
      "kind IN ('location', 'publication', 'locale', 'metafield_definition', 'entry', 'selling_plan_group')",
      name: "shop_references_kind_known"
    )
  end
end
