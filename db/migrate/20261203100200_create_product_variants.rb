class CreateProductVariants < ActiveRecord::Migration[8.1]
  def change
    create_table :product_variants do |t|
      t.references :product, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :external_id
      t.string :variant_key, null: false
      t.string :name, null: false
      t.jsonb :options, null: false, default: {}
      t.string :scale
      # Monetary values are exact decimals; never floats.
      t.decimal :full_price, precision: 12, scale: 2
      t.decimal :deposit_price, precision: 12, scale: 2
      t.decimal :remaining_balance, precision: 12, scale: 2
      t.jsonb :installment_plan, null: false, default: []
      t.string :currency
      t.string :price_source
      t.jsonb :dimensions
      t.jsonb :packaging_dimensions
      t.string :availability
      t.integer :position, null: false, default: 0
      t.jsonb :raw_data, null: false, default: {}
      t.timestamps
    end

    add_index :product_variants, [ :product_id, :variant_key ], unique: true
    add_index :product_variants, [ :product_id, :position ]
    add_index :product_variants, :full_price
  end
end
