# The stock of the shop's products (docs/SHOPIFY.md, "Stock").
#
#   bin/rails stock:check_suppliers     # read the listings behind the stock again, a batch at a time
#   bin/rails stock:purchases FILE=purchases.csv               # what the file would record
#   bin/rails stock:purchases FILE=purchases.csv WRITE=yes BY=anna@example.com
#
# Nothing schedules any of these. A scheduler may call stock:check_suppliers
# once the owner set one up (docs/HEROKU_DEPLOYMENT.md).
namespace :stock do
  desc "Read the supplier listings behind the shop's stock again (STOCK_CHECK_BATCH_SIZE, STOCK_CHECK_AFTER_HOURS)"
  task check_suppliers: :environment do
    trigger = ENV["DYNO"].to_s.start_with?("scheduler") ? "scheduler" : "cli"
    runs = Stock::SupplierCheck.new(trigger: trigger).call
    puts "No listing is due." if runs.empty?
    runs.each do |run|
      puts format("%-10s %-11s read=%d updated=%d unchanged=%d failed=%d requests=%d",
                  run.supplier.slug, run.status, run.products_updated + run.products_unchanged + run.products_failed,
                  run.products_updated, run.products_unchanged, run.products_failed, run.requests_count)
      run.error_summary.first(5).each { |error| puts "  ! [#{error['scope']}] #{error['message']}" }
    end
    exit 1 if runs.any? { |run| %w[failed blocked].include?(run.status) }
  end

  desc "Record purchases from a file (FILE=…; WRITE=yes BY=<name> to record, a dry run otherwise)"
  task purchases: :environment do
    path = ENV["FILE"].to_s.strip
    abort "Name the file: FILE=purchases.csv (or .json)." if path.empty? || !File.file?(path)
    write = ENV["WRITE"] == "yes"
    by = ENV["BY"].to_s.strip
    abort "Say who records the purchases: BY=<your e-mail address>." if write && by.empty?

    import = Stock::PurchaseImport.read(path)
    rows = write ? import.write!(by: by) : import.rows
    rows.each do |row|
      variant = row.shop_variant ? (row.shop_variant.sku || row.shop_variant.shopify_variant_id) : "-"
      puts format("line %-4d %-10s %-45s %4s  %-10s %-20s %s", row.line, row.status, variant.to_s.truncate(45), row.quantity, row.purchased_on, row.reference.to_s.truncate(20),
                  [ Stock::PurchaseImport::STATUSES[row.status], row.detail ].compact.join(": "))
    end
    counts = rows.group_by(&:status).transform_values(&:size)
    puts "#{rows.size} rows: #{counts.map { |status, count| "#{count} #{status}" }.join(', ').presence || 'none'}"
    puts "A dry run: nothing was recorded. WRITE=yes BY=<name> records the new rows." unless write
  rescue ArgumentError => e
    abort e.message
  end
end
