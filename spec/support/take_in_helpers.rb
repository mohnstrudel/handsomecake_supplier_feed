# A shop with older products the supplier still lists, on their way to being
# taken in for their stock (#51): the stand-in shop's products, the stored
# reading of its inventory, the catalogue's cards, and the recorded pages of
# the supplier behind them. Names and numbers are made up; the pages are the
# fixtures of spec/fixtures/fnc.
module TakeInHelpers
  SHOP_ENV = { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }.freeze
  # name: { the recorded page, the shop's product, its hero (what makes the card and the title one product), its variants' options }
  OLDER = {
    "messmer" => { number: 1, hero: "Mira", variants: { "mira" => { "Title" => "Default Title" } } },
    "yagami" => { number: 2, hero: "Tavi", variants: { "tavi-small" => { "Scale" => "1:6" }, "tavi-large" => { "Scale" => "1:4" } } },
    "ruri" => { number: 3, hero: "Orrin", variants: { "orrin-regular" => { "Edition" => "Regular" }, "orrin-other" => { "Edition" => "Blush" } } }
  }.freeze

  def older_id(name) = "gid://shopify/Product/#{OLDER.fetch(name)[:number]}"
  def older_title(name) = "Made-up Saga - #{OLDER.fetch(name)[:hero]} | by Nimbus Studio"
  def variant_number(name, index = 0) = (OLDER.fetch(name)[:number] * 100) + index
  def variant_id(name, index = 0) = "gid://shopify/ProductVariant/#{variant_number(name, index)}"

  # The picture of a card, put up at that time (nil: its name states none).
  def picture_of(external_id, at) = "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/698x707/products/#{external_id}/1/a.#{at ? "#{at.to_i}." : ''}jpg?c=2"

  # The card of a recorded page, its picture two years old.
  def older_card(name, walk:, picture_at: 2.years.ago, **attributes)
    catalogue_card("【IN-STOCK】Nimbus Studio #{OLDER.fetch(name)[:hero]}", id: fnc_id(name), walk: walk, url: fnc_url(name), kind: "in_stock", thumbnail_url: picture_of(fnc_id(name), picture_at), **attributes)
  end

  def older_rows(name, available: 5)
    OLDER.fetch(name)[:variants].each_with_index.map do |(sku, options), index|
      inventory_row(variant_number(name, index), product: OLDER.fetch(name)[:number], title: older_title(name), vendor: "Nimbus Studio", sku: sku, options: options,
                                                 position: index + 1, level: [ available, available, 0 ])
    end
  end

  # The same product as the stand-in shop has it.
  def older_in_shop(name, available: 5, **changes)
    variants = OLDER.fetch(name)[:variants].each_with_index.map do |(sku, options), index|
      shop_variant("id" => variant_id(name, index), "sku" => sku, "selectedOptions" => options.map { |option, value| { "name" => option, "value" => value } },
                   "inventoryItem" => { "id" => "gid://shopify/InventoryItem/#{variant_number(name, index)}", "tracked" => true, "unitCost" => nil },
                   "stock" => [ { "locationId" => StockHelpers::STOCK_LOCATION, "name" => "available", "quantity" => available } ])
    end
    shop_product(variants: variants, id: older_id(name), title: older_title(name), vendor: "Nimbus Studio", **changes)
  end

  # The catalogue, the stored inventory and the stand-in shop with these products. The shop's domain must be configured.
  def older_products(*names, supplier:, available: 5, picture_at: 2.years.ago)
    walk = catalogue_walks(supplier).last
    names.each { |name| older_card(name, walk: walk, picture_at: picture_at) }
    store_inventory(names.flat_map { |name| older_rows(name, available: available) }, at: 1.hour.ago)
    @shop = WritableShop.new(self, products: names.map { |name| older_in_shop(name, available: available) })
  end

  def take_ins(supplier) = OlderProducts::TakeIns.new(Admin::InventoryList.new({}).still_listed, supplier: supplier)
  def take_in_requests(supplier, by: "owner@example.com") = OlderProducts::TakeInRequests.new(by: by) { take_ins(supplier) }

  # What the page would carry for these products now: { ID => signature }.
  def shown_now(supplier, *names)
    rows = take_ins(supplier)
    names.to_h { |name| [ older_id(name), rows[older_id(name)].signature ] }
  end

  # What the page has chosen for these products beforehand: the pairs code found.
  def chosen_now(supplier, *names)
    rows = take_ins(supplier)
    names.to_h { |name| [ older_id(name), rows[older_id(name)].pairs ] }
  end

  # The page sent back as it was shown, but for these choices.
  def confirm_shown(supplier, *names, choices: {})
    take_in_requests(supplier).confirm(shown_now(supplier, *names), chosen_now(supplier, *names).merge(choices))
  end

  def ask_for(supplier, *names) = take_in_requests(supplier).read(shown_now(supplier, *names))
  def ask_of(name) = StockTakeIn.find_by(shopify_product_id: older_id(name))

  # The portion of an hour, after a synchronisation that went through.
  def read_portion(supplier, run: create(:sync_run, supplier: supplier, status: "succeeded"), **options)
    stub_fnc_robots
    Synchronization::StockListings.after_sync(supplier, run, **options)
  end

  # From the card to the taken-in product, through the code that does each part.
  def taken_in(*names, supplier:, choices: {})
    names.each { |name| stub_fnc_product(name) }
    ask_for(supplier, *names)
    read_portion(supplier)
    result = confirm_shown(supplier, *names, choices: choices)
    raise "not confirmed: #{result.refused.values} #{result.changed}" unless result.saved.size == names.size

    StockTakeInJob.perform_now(result.saved.map(&:id), ShopifyHelpers::SHOP)
    names.map { |name| ask_of(name).then { |ask| ask.taken_in? ? ShopProduct.find_by!(shopify_product_id: older_id(name)).prepared_product : raise("not taken in: #{ask.problem}") } }
  end
end

RSpec.configure { |config| config.include TakeInHelpers }
