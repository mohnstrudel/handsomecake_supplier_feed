# The shop's older products compared with the supplier's catalogue (#51, the
# revised plan, pull request 2; docs/SHOPIFY.md, "The older products and the
# supplier's catalogue"): what a person said, and since when the application
# knows a product of the shop. The classes themselves are stored nowhere:
# they are worked out from the reading, the cards and these rows each time.
#
# * vendor_decisions: a person's word that a vendor of the shop is not this
#   supplier's, or that it is after all. Rows are only added; the latest of
#   a vendor holds.
# * older_product_decisions: a person's word about one product of the shop:
#   which card of the catalogue it is, that the supplier no longer lists it,
#   that it is left out, or that an earlier word is taken back. Rows are only
#   added; the latest of a product holds, as long as what it rested on is
#   still so (OlderProducts::Classes).
# * shop_product_sightings: when a complete reading of the shop's inventory
#   first found a product. A product first read after the catalogue's walks
#   began may be of a listing newer than they are.
#
# None has a foreign key to the reading or to a card: a reading's variants
# are replaced by the next, and a decision outlives both.
class CreateOlderProductDecisions < ActiveRecord::Migration[8.1]
  def change
    create_table :vendor_decisions do |t|
      # As the shop writes it; empty for products without a vendor.
      t.string :vendor, null: false
      # The word that holds from this row on.
      t.boolean :not_suppliers, null: false
      t.string :decided_by, null: false
      t.datetime :created_at, null: false

      t.index %i[vendor id]
    end

    create_table :older_product_decisions do |t|
      t.string :shopify_product_id, null: false
      t.string :kind, null: false
      # The product as the page showed it: a word about another title is none.
      t.string :product_title, null: false
      t.string :vendor, null: false
      # For "card": the card that was chosen, by the supplier's ID, and its title then.
      t.references :supplier, foreign_key: true, index: false
      t.string :card_external_id
      t.string :card_title
      # The cards the page showed beside the product: [{ "id", "title" }], the supplier's both.
      t.jsonb :candidates, null: false, default: []
      t.string :decided_by, null: false
      t.datetime :created_at, null: false

      t.index %i[shopify_product_id id]
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "older_product_decisions_product_is_a_product"
      t.check_constraint "kind IN ('card', 'none', 'left_out', 'taken_back')", name: "older_product_decisions_kind_known"
      t.check_constraint "(kind = 'card') = (card_external_id IS NOT NULL AND supplier_id IS NOT NULL)", name: "older_product_decisions_card_names_its_card"
      t.check_constraint "jsonb_typeof(candidates) = 'array'", name: "older_product_decisions_candidates_are_a_list"
    end

    create_table :shop_product_sightings do |t|
      t.string :shopify_product_id, null: false
      t.datetime :first_read_at, null: false

      t.index :shopify_product_id, unique: true
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "shop_product_sightings_product_is_a_product"
    end

    # The products of the complete reading there is: it found them when it finished.
    reversible do |direction|
      direction.up do
        execute <<~SQL.squish
          INSERT INTO shop_product_sightings (shopify_product_id, first_read_at)
          SELECT DISTINCT items.shopify_product_id, readings.finished_at
          FROM shop_inventory_items items
          JOIN shop_inventory_readings readings ON readings.id = items.shop_inventory_reading_id
          WHERE readings.state = 'complete'
          ON CONFLICT (shopify_product_id) DO NOTHING
        SQL
      end
    end
  end
end
