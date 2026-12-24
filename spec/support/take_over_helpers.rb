# Products taken in for their stock that wait for the take-over (#51), many
# at once and without the supplier's pages: the prepared product on its hold,
# the link, the pairs, and the same product in the stand-in shop. Names and
# numbers are made up. TakeInHelpers goes the whole way from the card.
module TakeOverHelpers
  # { name => { sku => the units the shop has } }; the listing delivers unless says says otherwise.
  # Opens the stand-in shop as @shop, with its references read.
  def waiting_products(products, supplier:, now: Time.current, says: {})
    prepared = products.to_h do |name, variants|
      made = stocked_product(skus: variants.keys, listing: { supplier: supplier, original_title: "Made-up #{name}", availability: "in_stock", **says.fetch(name, {}) }, now: now)
      made.update!(hold: "stock_only")
      made.shop_product.update!(title: "Made-up Saga - #{name} | by Nimbus Studio")
      [ name, made ]
    end
    @shop = WritableShop.new(self, products: prepared.map { |name, made| in_shop(made, products.fetch(name)) })
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    prepared
  end

  def in_shop(prepared, units)
    link = prepared.shop_product
    variants = link.shop_variants.order(:id).map do |variant|
      shop_variant("id" => variant.shopify_variant_id, "sku" => variant.sku, "inventoryItem" => { "id" => variant.inventory_item_id, "tracked" => true, "unitCost" => nil },
                   "stock" => [ { "locationId" => StockHelpers::STOCK_LOCATION, "name" => "available", "quantity" => units.fetch(variant.sku) } ])
    end
    shop_product(variants: variants, id: link.shopify_product_id, title: link.title, vendor: "Nimbus Studio")
  end

  # The button "Read the shop's numbers", as its job does it.
  def read_waiting(now: Time.current)
    Stock::Reconciliation.new(client: shopify_client, now: now).call(ShopVariant.where(shop_product: ShopProduct.awaiting_take_over))
  end

  def take_overs = OlderProducts::TakeOvers.new
  def variant_of(sku) = ShopVariant.find_by!(sku: sku)

  # The page read and sent back as it was shown: { sku => the owner's own units }, 0 for every other variant of the products.
  def take_over(*prepared, own: {}, by: "owner@example.com")
    rows = take_overs
    ids = prepared.map { |one| one.shop_product.shopify_product_id }
    OlderProducts::TakeOverRequests.new(by: by).call(ids.index_with { |id| rows[id].signature },
                                                     ids.index_with { |id| rows[id].lines.to_h { |line| [ line.id.to_s, own.fetch(line.variant.sku, 0).to_s ] } })
  end

  def give_back(prepared, by: "owner@example.com") = Imports::Decisions.new(prepared.reload, by: by).give_stock_back

  # A person's maintenance run, on nobody's preview.
  def maintain(prepared, write: true, reader: nil)
    Shopify::Push.new(by: "owner@example.com", client: shopify_client(allow_mutations: write), seal: Seal::Client.new(token: nil), maintain: true, write: write,
                      **{ supplier_reader: reader }.compact).call(prepared.reload)
  end
end

RSpec.configure { |config| config.include TakeOverHelpers }
