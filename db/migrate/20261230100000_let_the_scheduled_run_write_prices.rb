# The prices by the scheduled run (#30, part 2; docs/IMPORT.md, "The prices,
# by themselves").
#
# shop_products.prices_seen: a digest of the prepared values (prices, costs,
# a warehouse location a person set) the scheduled run last compared with the
# shop's product (nil: never). prices_looked_at, prices_looked_for: when it
# last looked, and a digest of what was due then.
#
# scheduled_maintenances.prices_only: the attempt wrote prices, cost,
# discounts or a warehouse location a person set, and no stock; ends_discount:
# it ended a discount, and the business day's limit does not count it.
#
# discounts.sent, sent_at: the write of a discount that was sent and whose
# answer is not known, recorded before it is sent (Discount#sent!), as
# shop_variants.stock_sent is for the stock.
#
# import_runs.keeps_prices, price_stop: whether the run's work included the
# prices, and why it ended.
class LetTheScheduledRunWritePrices < ActiveRecord::Migration[8.1]
  def change
    change_table :shop_products, bulk: true do |t|
      t.string :prices_seen
      t.datetime :prices_looked_at
      t.string :prices_looked_for
    end
    add_check_constraint :shop_products, "(prices_looked_at IS NULL) = (prices_looked_for IS NULL)", name: "shop_products_prices_looked_for_something"

    change_table :scheduled_maintenances, bulk: true do |t|
      t.boolean :prices_only, null: false, default: false
      t.boolean :ends_discount, null: false, default: false
    end
    add_check_constraint :scheduled_maintenances, "NOT prices_only OR NOT (lowers OR cuts_to_zero OR place_only)", name: "scheduled_maintenances_prices_only_writes_no_stock"
    add_check_constraint :scheduled_maintenances, "NOT ends_discount OR prices_only", name: "scheduled_maintenances_a_discount_is_a_price"

    change_table :discounts, bulk: true do |t|
      t.jsonb :sent
      t.datetime :sent_at
    end
    add_check_constraint :discounts, "(sent IS NULL) = (sent_at IS NULL) AND (sent IS NULL OR closed_at IS NULL)", name: "discounts_sent_is_open"

    change_table :import_runs, bulk: true do |t|
      t.boolean :keeps_prices, null: false, default: false
      t.string :price_stop
    end
  end
end
