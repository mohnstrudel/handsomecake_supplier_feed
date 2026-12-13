# A fixed amount in euros a person took off the price of a variant of the
# shop (owner, 2026-12-10; issue #14). It stands beside the regular price:
# the maintenance run writes the regular price less the amount as the
# price and the regular price as the compare-at price, follows the regular
# price while the discount is on, and puts it back when it is over.
#
# regular_price_eur and sale_price_eur are what the latest run wrote,
# written_at is the first write and written_run_id the latest run that
# wrote (shop_pushes.run_id). closed_at says the discount is out of the
# shop: closed_run_id is the run that put the price back, empty where no
# run ever wrote it. One open discount per variant; a closed row is not
# changed, and no row is deleted.
class CreateDiscounts < ActiveRecord::Migration[8.1]
  def change
    create_table :discounts do |t|
      t.references :shop_variant, null: false, foreign_key: { on_delete: :restrict }
      t.decimal :amount_eur, precision: 10, scale: 2, null: false
      t.date :ends_on
      t.string :entered_by, null: false
      t.datetime :ended_at
      t.string :ended_by
      t.decimal :regular_price_eur, precision: 10, scale: 2
      t.decimal :sale_price_eur, precision: 10, scale: 2
      t.datetime :written_at
      t.uuid :written_run_id
      t.datetime :closed_at
      t.uuid :closed_run_id
      t.timestamps
    end
    add_index :discounts, :shop_variant_id, unique: true, where: "closed_at IS NULL", name: "index_discounts_one_open_per_variant"
    add_check_constraint :discounts, "amount_eur > 0", name: "discounts_amount_positive"
    add_check_constraint :discounts, "(ended_at IS NULL) = (ended_by IS NULL)", name: "discounts_ended_says_who"
    add_check_constraint :discounts, "(regular_price_eur IS NULL) = (sale_price_eur IS NULL) AND (regular_price_eur IS NULL) = (written_at IS NULL) " \
                                     "AND (regular_price_eur IS NULL) = (written_run_id IS NULL)", name: "discounts_written_together"
    add_check_constraint :discounts, "sale_price_eur IS NULL OR (sale_price_eur > 0 AND sale_price_eur < regular_price_eur)",
                         name: "discounts_sale_below_regular"
    add_check_constraint :discounts, "closed_run_id IS NULL OR closed_at IS NOT NULL", name: "discounts_closed_by_a_run_is_closed"
  end
end
