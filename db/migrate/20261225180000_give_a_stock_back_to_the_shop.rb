# The undo of a take-over (#51, the revised plan, pull request 5;
# docs/SHOPIFY.md, "Giving the stock back").
#
# shop_variants.giving_back_since, _by: a person gave the variant's stock
# back. The import still manages it until the next maintenance run has put
# back what the import had changed; then managed_since is empty again.
#
# stock_entries.reason gets "put_back": that one write.
#
# shop_variants.stock_sent: the stock write that was sent and not answered,
# recorded before it is sent (ShopVariant#stock_sent!); stock_sent_at: when.
class GiveAStockBackToTheShop < ActiveRecord::Migration[8.1]
  REASONS = %w[starting_stock refill cut_back sold_out listing_closed own_goods take_over].freeze

  def up
    change_table :shop_variants, bulk: true do |t|
      t.datetime :giving_back_since
      t.string :giving_back_by
      t.jsonb :stock_sent
      t.datetime :stock_sent_at
    end
    add_check_constraint :shop_variants, "(giving_back_since IS NULL) = (giving_back_by IS NULL) AND (giving_back_since IS NULL OR managed_since IS NOT NULL)",
                         name: "shop_variants_given_back_while_managed"
    add_check_constraint :shop_variants, "(stock_sent IS NULL) = (stock_sent_at IS NULL)", name: "shop_variants_stock_sent_has_a_time"
    reasons(REASONS + %w[put_back])
  end

  # A stock that was being given back stays with the import, without the
  # own units of its take-over, which the undo voided.
  def down
    execute "UPDATE stock_entries SET reason = 'own_goods' WHERE reason = 'put_back'"
    reasons(REASONS)
    remove_check_constraint :shop_variants, name: "shop_variants_stock_sent_has_a_time"
    remove_check_constraint :shop_variants, name: "shop_variants_given_back_while_managed"
    change_table :shop_variants, bulk: true do |t|
      t.remove :giving_back_since, :giving_back_by, :stock_sent, :stock_sent_at
    end
  end

  private

  def reasons(list)
    remove_check_constraint :stock_entries, name: "stock_entries_reason_known"
    add_check_constraint :stock_entries, "reason IN (#{list.map { |reason| "'#{reason}'" }.join(', ')})", name: "stock_entries_reason_known"
  end
end
