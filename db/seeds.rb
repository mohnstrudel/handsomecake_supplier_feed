# Idempotent: runs on every release (see Procfile) and never overwrites
# operator changes to an existing supplier's configuration.

fnc = Supplier.find_or_initialize_by(slug: "fnc")
if fnc.new_record?
  fnc.assign_attributes(
    name: "Fanatic Anime Store",
    base_url: "https://www.fanaticanimestore.com",
    adapter: "fnc",
    active: true,
    configuration: {
      "catalog_url" => "https://www.fanaticanimestore.com/shop-all/?sort=newest",
      # Hosts the HTTP client may contact for this supplier besides its own.
      "allowed_hosts" => [ "cdn11.bigcommerce.com" ],
      # FNC's robots.txt asks permitted crawlers for a 10 second crawl delay.
      "min_request_interval_seconds" => 10,
      "asset_request_interval_seconds" => 0.5,
      # FNC's robots.txt disallows generic crawlers ("User-agent: *" -> "Disallow: /").
      # "permission_granted" records that the supplier has authorised this integration;
      # set FNC_ROBOTS_POLICY=enforce to make the application refuse to crawl instead.
      "robots_policy" => ENV.fetch("FNC_ROBOTS_POLICY", "permission_granted"),
      "robots_permission_note" => ENV.fetch("FNC_ROBOTS_PERMISSION_NOTE", "Operator confirmed on 2026-12-03 that FNC authorises automated catalog access."),
      "option_price_lookup" => true,
      "verify_original_images" => true
    }
  )
  fnc.save!
  puts "Created supplier fnc (robots policy: #{fnc.robots_policy})"
end

if ENV["ADMIN_EMAIL"].present? && ENV["ADMIN_PASSWORD"].present?
  admin = AdminUser.find_or_initialize_by(email: ENV["ADMIN_EMAIL"].strip.downcase)
  if admin.new_record?
    admin.password = ENV["ADMIN_PASSWORD"]
    admin.save!
    puts "Created admin user #{admin.email}"
  end
end

# Model prices from config/ai_model_prices.yml. Missing entries are added,
# existing rows are never changed.
Ai::PriceList.sync!.each do |price|
  puts "Added model price #{price.provider} #{price.model} (valid from #{price.valid_from})"
end
