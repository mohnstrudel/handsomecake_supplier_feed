# A product the shop had is taken in for its stock alone (#51, the revised
# plan, pull request 4; docs/SHOPIFY.md, "Taken in for the stock").
#
# prepared_products.hold gets "stock_only": no step runs for such a product,
# and nothing of it but its stock is ever written.
#
# stock_take_ins: one row per product of the shop a person asked something
# for on the page "Take in for the stock": that the page of its listing is
# read ("asked"), or that it is taken in with the pairs they saw
# ("confirmed"), and what came of it. The row is the queue of both; who
# decided stays in import_decisions, and which product is which listing in
# shop_products and shop_variants.
class TakeProductsInForTheStock < ActiveRecord::Migration[8.1]
  def up
    hold("hold IS NULL OR hold IN ('paused', 'excluded', 'joined', 'stock_only')")

    create_table :stock_take_ins do |t|
      t.string :shopify_product_id, null: false, index: { unique: true }
      t.references :supplier, null: false, foreign_key: true, index: false
      t.string :card_external_id, null: false
      t.string :product_title, null: false
      t.string :state, null: false
      # A code of StockTakeIn::PROBLEMS: why the last thing asked for did not happen.
      t.string :problem
      # What the shop had available of the product when its listing was asked for: those with units on offer are read first.
      t.integer :units, null: false, default: 0
      # How often its listing's page could not be read.
      t.integer :failures, null: false, default: 0
      # { the shop's ID of a variant => the variant_key of the listing's variant }, as a person confirmed them.
      t.jsonb :pairs, null: false, default: {}
      # The shop's variants and the listing's as the page showed them: { "shop" => [[ID, SKU, options]], "listing" => [variant_key] }.
      t.jsonb :shown, null: false, default: {}
      t.string :requested_by, null: false
      t.datetime :requested_at, null: false
      t.datetime :finished_at
      t.timestamps

      t.index %i[state units]
      t.check_constraint "shopify_product_id ~ '^gid://shopify/Product/[0-9]+$'", name: "stock_take_ins_product_is_a_product"
      t.check_constraint "state IN ('asked', 'read', 'confirmed', 'taken_in', 'refused')", name: "stock_take_ins_state_known"
      t.check_constraint "(state = 'refused') = (problem IS NOT NULL)", name: "stock_take_ins_refused_says_why"
      t.check_constraint "(finished_at IS NULL) = (state IN ('asked', 'confirmed'))", name: "stock_take_ins_finished_when_done"
      t.check_constraint "jsonb_typeof(pairs) = 'object' AND jsonb_typeof(shown) = 'object'", name: "stock_take_ins_record_shapes"
      t.check_constraint "state <> 'confirmed' OR pairs <> '{}'::jsonb", name: "stock_take_ins_confirmed_has_pairs"
    end
  end

  # A product on the new hold keeps every run off it: it goes back as "paused".
  def down
    drop_table :stock_take_ins
    execute "UPDATE prepared_products SET hold = 'paused' WHERE hold = 'stock_only'"
    hold("hold IS NULL OR hold IN ('paused', 'excluded', 'joined')")
  end

  private

  def hold(rule)
    remove_check_constraint :prepared_products, name: "prepared_products_hold_known"
    add_check_constraint :prepared_products, rule, name: "prepared_products_hold_known"
  end
end
