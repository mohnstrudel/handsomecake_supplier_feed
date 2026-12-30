require "csv"

# Made-up exports of StoreMate (#107). No row, name or number is a real one.
# The columns with customers' data hold canaries, and so does every sale
# inside `units`: a spec proves that none of them is kept, logged or shown.
module StoremateHelpers
  # The columns the application reads, and the ones it must not.
  STOREMATE_COLUMNS = (Stock::Storemate::Export::COLUMNS + %w[sales sale_links tracking_numbers shipping_companies payments]).uniq.freeze
  CANARIES = {
    sale: "CanarySale Petra Muster", email: "canary.petra@example.test", link: "https://storemate.example.test/sales/canary-link", tracking: "CANARY-TRACK-4711",
    carrier: "CanaryCarrier", payment: "CanaryPayment 987.65", price: "7654.32", file: "canary-file-name-petra"
  }.freeze
  SHELF = "Shelf N".freeze
  SENT = StoremateWarehouse::LEFT_OUT.first
  WAITING = StoremateWarehouse::LEFT_OUT.last

  # The text of `units`: each unit { warehouse:, sale: a status or nil, shipped: }.
  def units_text(units)
    units.each_with_index.map do |unit, index|
      parts = [ "##{9000 + index}", "warehouse: #{unit.fetch(:warehouse, SHELF)}", "arrived: 2026-11-0#{(index % 9) + 1}" ]
      parts += [ "shipped: 2026-11-20", "carrier: #{CANARIES[:carrier]}", "tracking: #{CANARIES[:tracking]}" ] if unit[:shipped]
      parts << "shipping cost: 12.50"
      parts << "expenses: 3.00" if unit[:expenses]
      parts += [ "sale: #{CANARIES[:sale]} #{CANARIES[:email]}", "sale status: #{unit[:sale]}", "sale price: #{CANARIES[:price]}" ] if unit[:sale]
      parts.join(" | ")
    end.join("; ")
  end

  # Units in short: free, linked (an active sale) and closed (a cancelled
  # one) in a warehouse that counts, and units in others: others: { name => [without a sale, with one] }.
  def storemate_units(free: 0, linked: 0, closed: 0, others: {})
    [ {} ] * free + [ { sale: "processing", shipped: true } ] * linked + [ { sale: "cancelled" } ] * closed +
      others.flat_map { |name, (without, with)| [ { warehouse: name } ] * without + [ { warehouse: name, sale: "completed", shipped: true } ] * with.to_i }
  end

  # One purchase as a row of the export. units: a list for units_text. shop
  # and sku say which variant of the shop it is.
  def storemate_row(id, units: [], **changes)
    {
      "purchase_id" => id, "purchase_date" => "2026-10-15", "order_reference" => "MADE-UP-#{id}", "amount" => units.size, "product_id" => 40, "product_full_title" => "Made-up Statue",
      "variant_id" => 60, "variant" => "Regular", "variant_sku" => nil, "variant_deactivated_at" => nil, "shopify_product_id" => nil, "shopify_variant_id" => nil,
      "units_count" => units.size, "units_linked_to_sales" => units.count { |unit| unit[:sale] }, "units" => units_text(units),
      "sales" => "#{CANARIES[:sale]} <#{CANARIES[:email]}>", "sale_links" => CANARIES[:link], "tracking_numbers" => CANARIES[:tracking],
      "shipping_companies" => CANARIES[:carrier], "payments" => CANARIES[:payment]
    }.merge(changes.stringify_keys)
  end

  # The row of a variant of the shop, named by the shop's own numbers.
  def storemate_row_for(shop_variant, id, **changes)
    storemate_row(id, shopify_product_id: shop_variant.shop_product.shopify_product_id[/\d+\z/], shopify_variant_id: shop_variant.number, variant_sku: shop_variant.sku, **changes)
  end

  def storemate_csv(rows, columns: STOREMATE_COLUMNS, col_sep: ",")
    CSV.generate(col_sep: col_sep) do |csv|
      csv << columns
      rows.each { |row| csv << row.values_at(*columns) }
    end
  end

  # The second file, made now unless at says otherwise. sales: [ [ product, variant or nil, units ] ].
  def unlinked_sales_csv(sales, at: Time.current.utc.iso8601)
    CSV.generate do |csv|
      csv << Stock::Storemate::UnlinkedSales::COLUMNS
      sales.each { |product, variant, units| csv << [ product, variant, units, at ] }
    end
  end

  # A file as a form uploads it, under a name that is a canary.
  def storemate_file(text, name: "#{CANARIES[:file]}.csv")
    tempfile = Tempfile.new([ "storemate", ".csv" ], binmode: true)
    tempfile.write(text)
    tempfile.rewind
    Rack::Test::UploadedFile.new(tempfile, "text/csv", true, original_filename: name)
  end

  # Decides about warehouses: { name => whether it counts }. The usual three without an argument.
  def decide_warehouses(decisions = { SHELF => true, SENT => false, WAITING => false })
    decisions.each { |name, counts| StoremateWarehouse.by_name.find_or_initialize_by(name: name).update!(counts: counts, decided_by: "owner@example.com") }
  end

  # No canary, neither as it is nor in an inspected or escaped text.
  def expect_no_canary(text, where)
    CANARIES.each { |name, canary| expect(text).not_to include(canary), "#{where} holds the canary #{name}" }
  end
end

RSpec.configure { |config| config.include StoremateHelpers }
