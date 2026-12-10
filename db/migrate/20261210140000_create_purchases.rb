# Units the owner bought for a variant of the shop (owner, 2026-12-08: a
# proven purchase of X units is the new two). Until StoreMate is connected
# a person keeps this table up: in the admin interface, or from a file
# (bin/rails stock:purchases). A take-over records the units a person said
# the owner has (source take_over).
#
# A purchase is never deleted: a wrong one is voided, with who and when.
# A reference (an order's number) is recorded once per source and variant.
class CreatePurchases < ActiveRecord::Migration[8.1]
  def change
    create_table :purchases do |t|
      t.references :shop_variant, null: false, foreign_key: { on_delete: :restrict }
      t.integer :quantity, null: false
      t.date :purchased_on, null: false
      t.string :reference
      t.string :source, null: false
      t.string :entered_by, null: false
      t.datetime :voided_at
      t.string :voided_by
      t.timestamps
    end
    add_index :purchases, [ :source, :reference, :shop_variant_id ], unique: true, where: "reference IS NOT NULL AND voided_at IS NULL",
                                                                      name: "index_purchases_once_per_reference"
    add_check_constraint :purchases, "quantity > 0", name: "purchases_quantity_positive"
    add_check_constraint :purchases, "source IN ('manual', 'file', 'take_over')", name: "purchases_source_known"
    add_check_constraint :purchases, "(voided_at IS NULL) = (voided_by IS NULL)", name: "purchases_voided_says_who"
  end
end
