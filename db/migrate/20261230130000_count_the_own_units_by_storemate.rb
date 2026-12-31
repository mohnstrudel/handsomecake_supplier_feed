# How many own units each variant has according to StoreMate (#21, the third
# pull request; docs/SHOPIFY.md, "What StoreMate says, variant by variant").
# Worked out and shown; no stock rests on it.
#
# shop_quantities: the numbers the shop stated of a variant the import
# keeps, one after the other (ShopVariant#record_shop_quantity!). held_since:
# from when the shop has the number, by its own clock. sold: what the ledger
# offered less the number, as it was then; below 0 where the shop has more
# than was offered. lowest_only: the number came late or while a write had no
# answer: it is no word on what is sold now, only on the lowest since then.
#
# storemate_counts: one row per variant and change (Stock::Storemate::Counts).
# free: the units StoreMate has free, those sold and not linked taken off.
# as_of: until when StoreMate certainly knows the shop's sales. sold_since:
# what the shop sold and StoreMate may not know. units: what sold_since is
# taken off, free or, in doubt, less. own: what is left. doubts: why the
# reading is not sure; before and most: the two numbers own is the smaller of
# then. counted_at: when it last came out so.
#
# Both follow a variant that is deleted: the version before this one knows
# neither table and must not be stopped by a row in them.
class CountTheOwnUnitsByStoremate < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_quantities do |t|
      t.references :shop_variant, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.integer :available, null: false
      t.integer :sold, null: false
      t.datetime :held_since, null: false
      t.boolean :lowest_only, null: false, default: false
      t.datetime :created_at, null: false
      t.index %i[shop_variant_id held_since]
    end

    create_table :storemate_counts do |t|
      t.references :shop_variant, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.integer :free, null: false
      t.integer :units, null: false
      t.integer :sold_since, null: false
      t.integer :own, null: false
      t.string :doubts, array: true, null: false, default: []
      t.integer :before
      t.integer :most
      t.datetime :as_of, null: false
      t.datetime :counted_at, null: false
      t.datetime :created_at, null: false
      t.index %i[shop_variant_id id]
      t.check_constraint "sold_since >= 0 AND own = units - sold_since", name: "storemate_counts_adds_up"
      t.check_constraint "(doubts = '{}' AND units = free AND before IS NULL AND most IS NULL) OR (doubts <> '{}' AND before IS NOT NULL AND most IS NOT NULL AND own = LEAST(before, most))",
                         name: "storemate_counts_in_doubt_the_smaller"
    end
  end
end
