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

  desc "Read what a product in the shop refers to (location, sales channels, languages, metafield definitions and their entries) " \
       "and take the shop's franchises into the directory. Sends queries only."
  task references: :environment do
    abort "Shopify is not configured. Nothing was sent. See docs/SHOPIFY.md." unless Shopify::Client.new.configured?

    begin
      result = Shopify::ReferenceSync.call
    rescue Shopify::Error => e
      abort "The shop's references were not read, and what was stored is unchanged: #{e.message}"
    end

    puts "Shop references read at #{result.reading.read_at.utc.iso8601} (nothing was changed in the shop):"
    result.reading.counts.sort.each { |kind, count| puts "  #{kind.ljust(34)} #{count}" }
    if (franchises = result.franchises)
      puts "", "Franchises of the shop in the directory: #{franchises.linked} linked, of these #{franchises.created} new."
      puts "  The shop has these names more than once (the first entry is used): #{franchises.duplicates.uniq.join(', ')}" if franchises.duplicates.any?
      puts "  Prepared products looked at again: #{result.products_refreshed}"
    else
      puts "", "The shop defines no franchise metafield (#{Shopify::References::NAMESPACE}.franchise): no franchise was taken over."
    end
  end

  desc "What prepared products would be in the shop (a plan; nothing is written). Options: PRODUCTS=12,15 (supplier product IDs; " \
       "default: every product that is ready) LIMIT=20 CHECK=no (do not ask the shop for existing SKUs and titles)"
  task plan: :environment do
    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    limit = ENV["LIMIT"].to_s.match?(/\A\d+\z/) ? ENV["LIMIT"].to_i : 20
    scope = PreparedProduct.includes(:franchise, :variants, :supplier_product, images: :product_image).order(:id)
    scope = ids.any? ? scope.joins(:sources).where(prepared_product_sources: { product_id: ids }).distinct : scope.in_state("ready")
    products = scope.limit(limit).to_a
    abort "No prepared product was found#{ids.any? ? ' for these IDs' : ' that is ready'}. See bin/rails imports:status." if products.empty?

    references = Shopify::References.new
    client = Shopify::Client.new
    existing = Shopify::ExistingProducts.new(client: client) if client.configured? && ENV["CHECK"].to_s.strip.downcase != "no"

    begin
      plans = products.map { |prepared| Shopify::ProductPlan.call(prepared, references: references, existing: existing) }
    rescue Shopify::Error => e
      abort "The shop could not be asked for existing products: #{e.message}"
    end

    products.zip(plans).each { |prepared, plan| puts Shopify::PlanReport.text(plan, prepared), "" }
    puts "#{plans.count { |plan| !plan.blocked? }} of #{plans.size} could be created as drafts. Nothing was written: this application cannot change the shop yet."
    puts "The shop was #{existing ? 'asked' : 'not asked'} for existing SKUs and titles."
    puts "Full plans: #{Shopify::PlanReport.write(plans)}"
  end
end
