namespace :shopify do
  desc "Read how the shop is set up (read-only; writes a report under tmp/shopify). " \
       "Options: PRODUCTS=5 SAMPLE_QUERY=tag:SMM SCAN=2000 SELLING_PLAN_GROUP=gid://shopify/SellingPlanGroup/… FIND=<id>,<id>"
  task inspect: :environment do
    unless FeedSettings.shopify_configured?
      missing = []
      missing << "SHOPIFY_SHOP_DOMAIN (the shop's <name>.myshopify.com domain)" unless FeedSettings.shopify_shop_domain
      unless FeedSettings.shopify_admin_token || (FeedSettings.shopify_client_id && FeedSettings.shopify_client_secret)
        missing << "SHOPIFY_CLIENT_ID and SHOPIFY_CLIENT_SECRET (or SHOPIFY_ADMIN_TOKEN of an older custom app)"
      end
      abort "Shopify is not configured. Nothing was sent. Missing: #{missing.join('; ')}. See docs/SHOPIFY.md."
    end

    number = ->(key, default) { ENV[key].to_s.match?(/\A\d+\z/) ? ENV[key].to_i : default }
    inspection = Shopify::Inspection.new(
      sample: number.call("PRODUCTS", 5), scan_limit: number.call("SCAN", 2_000),
      sample_query: ENV.key?("SAMPLE_QUERY") ? ENV["SAMPLE_QUERY"] : Shopify::Inspection::SAMPLE_QUERY,
      selling_plan_group: ENV["SELLING_PLAN_GROUP"]
    )

    begin
      report = inspection.call
    rescue Shopify::Error => e
      abort "The inspection ended: #{e.message}"
    end

    path = Shopify::InspectionReport.write(report)
    puts Shopify::InspectionReport.summary(report, references: ENV["FIND"].to_s.split(","))
    puts "Full report: #{path}"
  end
end
