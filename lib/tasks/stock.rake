# The stock of the shop's products (docs/SHOPIFY.md, "Stock").
#
#   bin/rails stock:check_suppliers     # read the listings behind the stock again, a batch at a time
#   bin/rails stock:purchases FILE=purchases.csv               # what the file would record
#   bin/rails stock:purchases FILE=purchases.csv WRITE=yes BY=anna@example.com
#   bin/rails stock:reconcile           # read the shop's stock (queries only) and record it
#   bin/rails stock:status              # what the database knows, and what a maintenance run would write
#
# The daily run (bin/rails daily:run, docs/HEROKU_DEPLOYMENT.md, step 5)
# reads the listings behind the stock and the shop's stock every morning, as
# stock:check_suppliers and stock:reconcile do by hand. None of these writes
# to the shop.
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

  desc "Read the shop's stock of every variant the import knows and record it: queries only, nothing is written to the shop"
  task reconcile: :environment do
    abort "Shopify is not configured. Nothing was read. See docs/SHOPIFY.md." unless FeedSettings.shopify_configured?

    result = Stock::Reconciliation.new.call
    puts "Read #{result.read} variants of the shop and recorded #{result.recorded} (a number older than the one known is not recorded)."
    result.unknown.each { |variant| puts "  ! #{variant.sku || variant.shopify_variant_id}: the shop does not know its inventory item #{variant.inventory_item_id}." }
    result.not_stocked.each { |variant| puts "  ! #{variant.sku || variant.shopify_variant_id}: the shop keeps no stock of it at the location." }
    Rake::Task["stock:status"].invoke
  rescue Shopify::Error => e
    abort "The shop's stock was not read: #{e.message}"
  end

  desc "What the database knows about the shop's stock, and what a maintenance run would write (no request)"
  task status: :environment do
    rows = Stock::Status.rows
    puts "No variant of the shop is known yet." if rows.empty?
    rows.group_by { |row| row.variant.shop_product }.each do |link, group|
      puts "#{link.shopify_product_id} (prepared product #{link.prepared_product_id}, #{link.origin}):"
      group.each { |row| puts "  #{Stock::Status.line(row)}" }
    end
    counts = Stock::Status.counts(rows)
    puts "#{counts['variants']} variants, #{counts['managed']} managed by the import: #{counts['not_at_target']} not at the rule's number, " \
         "#{counts['not_read']} not read, #{counts['listings_closed']} products with a closed or gone listing that are still on offer, " \
         "#{counts['raised_elsewhere']} variants with more in the shop than the import last wrote, #{counts['dropped']} variants not paired with their open listing any more, " \
         "#{counts['unanswered']} variants whose last write got no answer yet."
    puts "A maintenance run writes them: bin/rails shopify:push MAINTAIN=yes (a dry run unless WRITE=yes)." if counts["not_at_target"].positive?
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
