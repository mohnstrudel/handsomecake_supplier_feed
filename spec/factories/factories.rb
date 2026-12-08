FactoryBot.define do
  factory :supplier do
    sequence(:slug) { |n| "supplier#{n}" }
    name { "Supplier #{slug}" }
    base_url { "https://#{slug}.example.com" }
    adapter { "fnc" }
    active { true }
    configuration { { "robots_policy" => "enforce" } }

    # Fanatic Anime Store as seeded in production (db/seeds.rb).
    factory :fnc_supplier do
      slug { "fnc" }
      name { "Fanatic Anime Store" }
      base_url { "https://www.fanaticanimestore.com" }
      configuration do
        {
          "catalog_url" => "https://www.fanaticanimestore.com/shop-all/?sort=newest",
          "allowed_hosts" => [ "cdn11.bigcommerce.com" ],
          "min_request_interval_seconds" => 10,
          "asset_request_interval_seconds" => 0.5,
          "robots_policy" => "permission_granted",
          "option_price_lookup" => true,
          "verify_original_images" => true
        }
      end
    end
  end

  factory :product do
    supplier
    sequence(:external_id) { |n| (30_000 + n).to_s }
    sequence(:source_url) { |n| "#{supplier.base_url}/product-#{n}/" }
    sequence(:original_title) { |n| "Product #{n}" }
    extraction_status { "pending" }
    availability { "unknown" }
    first_seen_at { 2.days.ago }
    last_seen_at { 1.hour.ago }

    # A product whose details have been extracted.
    trait :published do
      extraction_status { "complete" }
      availability { "preorder" }
      studio { "Example Studio" }
      character { "Example Character" }
      franchise { "Example Franchise" }
      scale { "1:6" }
      currency { "USD" }
      min_full_price { BigDecimal("300.00") }
      max_full_price { BigDecimal("300.00") }
      published_at { 1.day.ago }
      content_changed_at { 1.day.ago }
      last_scraped_at { 1.day.ago }
    end

    trait :failed do
      extraction_status { "failed" }
      consecutive_failures { 1 }
      last_attempted_at { 3.hours.ago }
      last_error { { "class" => "Http::StatusError", "message" => "boom" } }
    end
  end

  factory :product_variant do
    product
    sequence(:variant_key) { |n| "variant-#{n}" }
    name { "Default" }
    full_price { BigDecimal("300.00") }
    deposit_price { BigDecimal("100.00") }
    remaining_balance { BigDecimal("200.00") }
    currency { "USD" }
    price_source { "storefront_option_price" }
    position { 0 }
  end

  factory :product_image do
    product
    sequence(:image_key) { |n| "image-#{n}" }
    sequence(:original_url) { |n| "https://cdn.example.com/images/original/#{n}.jpg?c=2" }
    sequence(:position) { |n| n }
    primary { false }
    url_origin { "page" }
    verification_status { "unverified" }
  end

  factory :product_change do
    product
    change_type { "price_change" }
    field_name { "variants.default.full_price" }
    previous_value { { "value" => "300.00" } }
    new_value { { "value" => "320.00" } }
    detected_at { Time.current }
  end

  factory :sync_run do
    supplier
    mode { "incremental" }
    trigger { "cli" }
    status { "succeeded" }
    started_at { 10.minutes.ago }
    finished_at { 5.minutes.ago }
    duration_ms { 300_000 }
    catalog_scan_complete { true }
  end

  factory :ai_model_price do
    provider { "openai" }
    model { "gpt-6-luna" }
    input_per_million { BigDecimal("0.10") }
    cached_input_per_million { BigDecimal("0.01") }
    cache_write_per_million { BigDecimal("0.125") }
    output_per_million { BigDecimal("0.50") }
    currency { "USD" }
    valid_from { Date.new(2026, 12, 7) }
  end

  # A finished, paid model call.
  factory :ai_request do
    provider { "openai" }
    model { "gpt-6-luna" }
    purpose { "content_review" }
    prompt_version { "1" }
    sequence(:fingerprint) { |n| Digest::SHA256.hexdigest("request-#{n}") }
    status { "succeeded" }
    estimated_cost { BigDecimal("0.01") }
    cost_basis { "usage" }
    started_at { Time.current }
    finished_at { Time.current }

    trait :reserved do
      status { "reserved" }
      reserved_cost { BigDecimal("0.01") }
      estimated_cost { nil }
      cost_basis { "none" }
      finished_at { nil }
    end
  end

  # An ECB reference rate: how many USD one EUR buys.
  factory :exchange_rate do
    base_currency { "EUR" }
    quote_currency { "USD" }
    rate { BigDecimal("1.0865") }
    sequence(:rate_date) { |n| Date.new(2026, 1, 1) + n }
    source { "ecb" }
    fetched_at { Time.current }
  end

  factory :franchise do
    sequence(:name) { |n| "Franchise #{n}" }
    status { "confirmed" }
    origin { "shop" }

    after(:create) do |franchise|
      [ franchise.name, franchise.official_name ].compact.each do |name|
        franchise.aliases.create!(name: name, name_key: Imports::Names.title_key(name))
      end
    end
  end

  # A product of the shop in preparation, with the supplier listing it is made from.
  factory :prepared_product do
    sequence(:import_key) { |n| "supplier:#{40_000 + n}" }

    transient do
      supplier_product { nil }
    end

    after(:create) do |prepared, evaluator|
      product = evaluator.supplier_product
      prepared.sources.create!(product: product, role: "primary", source_url: product.source_url) if product
    end
  end

  factory :prepared_variant do
    prepared_product
    sequence(:variant_key) { |n| "variant-#{n}" }
    name { "Regular / 1:6" }
    edition { "Regular" }
    scale { "1:6" }
    scale_basis { "stated" }
    supplier_price_usd { BigDecimal("300.00") }
  end

  factory :prepared_image do
    prepared_product
    product_image
    sequence(:position) { |n| n }
    sequence(:sha256) { |n| format("%064x", n) }
    status { "approved" }
    reviewed_status { "approved" }
  end

  factory :admin_user do
    sequence(:email) { |n| "admin#{n}@example.com" }
    password { "correct-horse-battery-staple" }
  end

  # An OAuth client as an administrator registers it under "Connected apps".
  factory :oauth_application, class: "Doorkeeper::Application" do
    name { "ChatGPT" }
    redirect_uri { "https://chatgpt.com/connector/oauth/test-callback" }
    scopes { "feed:read offline_access" }
    confidential { true }

    trait :public do
      confidential { false }
    end
  end
end
