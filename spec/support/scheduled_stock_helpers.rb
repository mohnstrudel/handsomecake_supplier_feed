# Products of the stand-in shop whose stock the scheduled run keeps (#30):
# prepared as the import prepares them, created in the WritableShop by a
# person's push with a starting stock of 2, and the settings that release
# the stock to the scheduled run, against the stand-ins only.
module ScheduledStockHelpers
  # One character per listing number, so that no product looks like another to the shop.
  STOCK_CHARACTERS = %w[Messmer Malenia Radahn Godrick Rennala Ranni Morgott Melina].freeze
  PERSON = "owner@example.com".freeze

  # The settings of a scheduled run that keeps the stock, against the stand-in shop.
  def stock_released(stage: "dry_run")
    { "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP,
      "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
  end

  # The model's analysis names the character of the listing's number.
  def stub_stock_pipeline
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring") unless Franchise.exists?(name: "Elden Ring")
    stub_openai_pipeline("product_analysis" => lambda do |body|
      number = openai_text(body)[/Statue (\d+)/, 1].to_i
      openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => STOCK_CHARACTERS.fetch(number), "confidence" => "high" } ])))
    end)
  end

  # The stand-in shop, with its references read as the operator reads them.
  def open_stock_shop(**options)
    @shop = WritableShop.new(self, **options)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    @shop
  end

  # A product the import created by a person's push, with a starting stock
  # of 2, its listing read just now: a pre-order without a stated number.
  def kept_product(number, supplier:, **attributes)
    listing = supplier_listing(
      supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ], last_scraped_at: Time.current,
      **attributes
    )
    prepared = prepare(listing).prepared
    raise "not ready: #{prepared.state}" unless prepared.ready?

    push = Shopify::Push.new(by: PERSON, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared.reload)
    # A pre-order lacks its instalment plan without Seal: the product is created all the same.
    raise "not created: #{push.status} #{push.problems.map { |problem| problem['code'] }}" unless prepared.reload.shop_product&.created?

    # The person's push is older than the half hour a person is left alone.
    prepared.shop_pushes.update_all(created_at: 2.hours.ago, finished_at: 2.hours.ago)
    @shop.mutations.clear
    shopify_requests.clear
    prepared.reload
  end

  def sku_of(number) = "dragon-studio-#{STOCK_CHARACTERS.fetch(number).downcase}"
  def kept_variant(prepared) = prepared.reload.shop_product.shop_variants.sole
  def listing_of(prepared) = prepared.supplier_product

  # The supplier's listing as the synchronisation leaves it after a reading.
  def supplier_says(prepared, at: Time.current, **attributes) = listing_of(prepared).update_columns(last_scraped_at: at, **attributes)

  # A reader of listings, as the synchronisation would: they are fresh afterwards.
  def fresh_listings(reads = [])
    ->(ids) { reads << ids.sort && Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
  end

  # A stock attempt of the scheduled run, on a dry run of it that planned
  # the steps given ([inventory item, from, to]).
  def stock_attempt(prepared, steps: [], status: "done", at: Time.current, lowers: true, run: nil, push: nil)
    run ||= ImportRun.create!(stage: "dry_run", status: "done", trigger: "cli", started_at: at, finished_at: at, batch_limit: 1, keeps_stock: true)
    planned = steps.map do |item, from, to|
      { "name" => "stock", "status" => "planned", "operation" => "SetStock", "about" => { "sku" => "x", "rule" => "sold_out", "from" => from, "to" => to },
        "variables" => { "input" => { "name" => "available", "reason" => "correction", "quantities" => [ { "inventoryItemId" => item, "changeFromQuantity" => from, "quantity" => to } ] } } }
    end
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, steps: planned, created_at: at, finished_at: at)
    ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: preview, shop_push: push, shop_domain: ShopifyHelpers::SHOP, lowers: lowers,
                                 started_at: at, status: status, finished_at: (at if status))
  end
end

RSpec.configure { |config| config.include ScheduledStockHelpers }
