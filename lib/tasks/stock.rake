# The stock of the shop's products (docs/SHOPIFY.md, "Stock").
#
#   bin/rails stock:check_suppliers     # read the listings behind the stock again, a batch at a time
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
end
