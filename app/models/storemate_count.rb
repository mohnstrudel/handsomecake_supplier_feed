# How many own units a variant has according to StoreMate, one row per
# variant and change (#21; docs/SHOPIFY.md, "What StoreMate says, variant by
# variant"). Written by Stock::Storemate::Counts alone. It is shown and
# nothing else: no stock rule, no dry run and no write reads it.
#
# free: the units the reading has free, those sold and not linked yet taken
# off; below 0 where more was sold than is there. as_of: until when StoreMate
# certainly knew the shop's sales. sold_since: what the shop sold and StoreMate
# may not know (ShopQuantity.sold_since). own = units - sold_since.
#
# units is free where the reading is sure. In doubt (doubts:
# Stock::Storemate::Holdings::DOUBTS) own is the smaller of before, what
# counted until then, and most, what the reading allows at most; units is what
# gives that number.
#
# While StoreMate comes out the same, the last row stays and its two times
# move: as_of and counted_at.
class StoremateCount < ApplicationRecord
  # Rows kept per variant: enough to see how a number came about.
  KEPT = 30

  belongs_to :shop_variant, inverse_of: :storemate_counts

  # SQL, for a row of shop_variants: its count in force, the last one since
  # the import keeps the variant. One from before a second take-over is over.
  IN_FORCE = <<~SQL.squish.freeze
    (SELECT counts.* FROM storemate_counts counts WHERE counts.shop_variant_id = shop_variants.id AND counts.as_of >= shop_variants.managed_since ORDER BY counts.id DESC LIMIT 1)
  SQL

  # SQL, beside a row of IN_FORCE named `counted`: what the shop sold since,
  # and the own units, both as they are now. A sale the shop reported after the
  # count is taken off at once, without a new row.
  SOLD_NOW = "COALESCE(#{ShopQuantity.sold_since('counted.as_of')}, counted.sold_since)".freeze
  OWN_NOW = "(counted.units - #{SOLD_NOW})".freeze

  def self.forget_old!
    ranked = select("id, ROW_NUMBER() OVER (PARTITION BY shop_variant_id ORDER BY id DESC) AS place")
    where("id IN (SELECT id FROM (#{ranked.to_sql}) ranked WHERE place > ?)", KEPT).delete_all
  end
end
