# Two decisions of the owner (2026-12-09): a scale is no longer estimated
# from the height, and a SKU names edition, colour and scale only where the
# variants of a product differ in them.
class RemoveScaleBasisFromPreparedVariants < ActiveRecord::Migration[8.1]
  def up
    # A variant has the scale the supplier states or a person set, or none.
    execute "UPDATE prepared_variants SET scale = NULL, field_origins = field_origins - 'scale' WHERE scale_basis = 'estimated'"
    # Every SKU a rule built is void: the next preparation assigns it again
    # (Imports::Sku::VERSION), and until then a variant without a SKU blocks
    # every write to the shop. A SKU a person set stays.
    execute "UPDATE prepared_variants SET sku = NULL, field_origins = field_origins - 'sku' WHERE sku IS NOT NULL AND NOT ('sku' = ANY(locked_fields))"
    execute <<~SQL.squish
      UPDATE prepared_variants
      SET field_origins = field_origins - 'scale_basis', locked_fields = array_remove(locked_fields, 'scale_basis')
      WHERE field_origins ? 'scale_basis' OR 'scale_basis' = ANY(locked_fields)
    SQL
    remove_column :prepared_variants, :scale_basis
  end

  def down
    add_column :prepared_variants, :scale_basis, :string
    execute "UPDATE prepared_variants SET scale_basis = 'stated' WHERE scale IS NOT NULL"
  end
end
