# One variant the import keeps, the shop and StoreMate, hour by hour (#21): the
# clock times are those of the plan's worked examples. Every name and number is
# made up. `counted` hands a reading to Stock::Storemate::Counts as
# CountedReading does once the shop was read.
module StoremateCountHelpers
  COUNTED_SINCE = Time.utc(2026, 12, 21, 8)

  def clock(text) = Time.utc(2026, 12, 21, *text.split(":").map(&:to_i))

  # A variant taken over at 8:00 with `had` units on offer.
  def storemate_variant(had: 3, bought: 3, sku: "made-up-orrin", origin: "existing", at: COUNTED_SINCE)
    variant = stocked_product(skus: [ sku ], origin: origin, now: at).shop_product.shop_variants.sole
    variant.update!(location_id: StockHelpers::STOCK_LOCATION, managed_since: at, managed_by: "owner@example.com", purchases_count_from: at.to_date + 1)
    if origin == "created" then started_with(variant, had, at: at)
    else variant.stock_entries.create!(reason: "take_over", quantity_after: had, change: had, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: at)
    end
    variant.purchases.create!(quantity: bought, purchased_on: at.to_date, source: "take_over", entered_by: "owner@example.com") if bought.positive?
    variant
  end

  # The shop says it has so many, and since when.
  def shop_says(variant, available, since:, via: "reading", at: Time.current)
    variant.record_shop_quantity!(available, at: since, via: via, location: StockHelpers::STOCK_LOCATION, read_at: at).tap { variant.reload }
  end

  # The import wrote a number, and the shop took it.
  def import_writes(variant, to, reason: "own_goods", at: Time.current)
    from = variant.reload.shop_available
    variant.stock_entries.create!(reason: reason, quantity_before: from, quantity_after: to, change: to - from, location_id: StockHelpers::STOCK_LOCATION, recorded_by: "owner@example.com", created_at: at)
    shop_says(variant, to, since: at, via: "push", at: at)
  end

  # What StoreMate has of the variant: units without a sale, with one, and in
  # a warehouse that does not count; sold and not linked yet.
  def storemate_has(variant, free: 0, linked: 0, sent: 0, undecided: 0, unlinked: 0, **changes)
    kinds = [ [ {}, free ], [ { sale_linked: true, sale_status: "completed" }, linked ], [ { warehouse_id: 4, warehouse_name: StoremateHelpers::SENT }, sent ], [ { warehouse_id: 9, warehouse_name: "Shelf Q" }, undecided ] ]
    units = kinds.flat_map { |kind, count| [ kind ] * count }.each_with_index.map { |kind, index| api_unit(variant.id * 1000 + index, **api_ids(variant), **kind) }
    { units: units, sales: (unlinked.positive? ? [ api_sale(quantity: unlinked, **api_ids(variant).except(:sku, :shopify_product_id)) ] : []) }.merge(changes)
  end

  def api_ids(variant) = { purchase_id: variant.id, product_id: variant.shop_product_id, variant_id: variant.id, **api_shop(variant) }

  # StoreMate is read, and the kept reading counted. s: until when it surely
  # knew the sales; it states five minutes more.
  def counted(has, s:, ids: ShopVariant.kept.ids, stated: s && s + StoremateUpload::SALES_MARGIN)
    result = read_storemate(api_answer(units: has[:units], sales: has.fetch(:sales, []), without_units: has.fetch(:without_units, []), shopify_sales_synced_at: stated&.iso8601))
    result = Stock::Storemate::Reading.new.use(result.reading.id, by: "owner@example.com") && result if result.status == "waiting"
    Stock::Storemate::Counts.new(StoremateUpload.reading, ids: ids).call
    result
  end

  # What the comparison shows of the variant.
  def compared(variant)
    comparison = Stock::Storemate::Comparison.new
    Stock::Storemate::Comparison::LISTS.keys.each { |list| comparison.rows(comparison.list(list)).each { |row| return row if row.variant.id == variant.id } }
    nil
  end

  # StoreMate's own units as they are now, below 0 as it is.
  def own_by_storemate(variant)
    scope = ShopVariant.where(id: variant.id).joins("CROSS JOIN LATERAL #{StoremateCount::IN_FORCE} counted")
    scope.pick(Arel.sql(StoremateCount::OWN_NOW))
  end
end

RSpec.configure { |config| config.include StoremateCountHelpers }
