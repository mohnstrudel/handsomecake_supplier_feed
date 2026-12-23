require "rails_helper"

# A reading of the shop's inventory and its variants (#51): one at a time,
# complete or not kept, and the complete one replaced by the next.
RSpec.describe ShopInventoryReading do
  include ShopifyHelpers

  let(:shop) { ShopifyHelpers::SHOP }

  around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => shop, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { example.run } }

  def found(*ids, **variant)
    stub_shopify(shopify_ok(shop_inventory(ids.map { |id| inventory_variant(id, **variant) })))
    Shopify::Inventory.new(client: shopify_client, location: ShopifyHelpers::STOCK_PLACE["id"]).call
  end

  def request(**options) = ShopInventoryReading.request!(by: "owner@example.com", **options)

  def read(*ids, **variant)
    request.tap do |reading|
      reading.claim!
      reading.complete!(found(*ids, **variant))
    end
  end

  describe ".request!" do
    it "asks for one reading at a time" do
      first = request

      expect(first).to have_attributes(state: "reading", requested_by: "owner@example.com", shop_domain: shop, started_at: nil, finished_at: nil)
      expect(request).to be_nil
      expect(described_class.count).to eq(1)
      expect([ described_class.open, described_class.current ]).to eq([ first, nil ])
    end

    it "closes a reading nobody finished in time, and asks anew" do
      first = request(now: 6.minutes.ago)

      second = request

      expect(first.reload).to have_attributes(state: "failed", failure: described_class::BROKEN_OFF, error_class: nil)
      expect(first.finished_at).to be_present
      expect(second).to have_attributes(state: "reading")
      expect(described_class.last_failure).to eq(first)
    end

    it "waits five minutes, and says of a reading closed after them what holds whether its job is gone or still reads" do
      expect(described_class::WAIT).to eq(5.minutes)
      expect(described_class::BROKEN_OFF).to eq(
        "The reading had not finished after 5 minutes when the next one was asked for: it took longer, the background jobs were not running, " \
        "or its job was broken off. Nothing of it was kept."
      )
      request(now: 4.minutes.ago)

      expect(request).to be_nil
    end

    # A double press: both requests find no reading, and the database lets one of them in.
    it "gives nothing to the second of two requests at once, and leaves the first its reading" do
      first = request
      allow(described_class).to receive(:lock).and_return(described_class.none)

      expect(request).to be_nil

      expect(described_class.pluck(:id, :state)).to eq([ [ first.id, "reading" ] ])
    end

    it "counts the time of a reading the job has from its start" do
      first = request(now: 20.minutes.ago)
      first.claim!(now: 4.minutes.ago)

      expect(first).to be_pending
      expect(request).to be_nil
      expect(first.reload).to be_reading

      first.update_columns(started_at: 5.minutes.ago)
      expect([ first.pending?, first.broken_off? ]).to eq([ false, true ])
    end

    it "has one open and one complete at most, by the database" do
      read(1)
      request

      expect { described_class.transaction(requires_new: true) { described_class.create!(requested_by: "x@example.com", shop_domain: shop) } }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(described_class.pluck(:state)).to contain_exactly("complete", "reading")
    end
  end

  describe "#claim!" do
    it "is taken once, and not at all once it was closed" do
      reading = request

      expect([ reading.claim!, reading.claim! ]).to eq([ true, false ])
      expect(reading.started_at).to be_present

      reading.fail!("no")
      other = request(now: 1.hour.ago)
      request
      expect(other.reload).to be_failed
      expect(other.claim!).to be(false)
      expect(other.started_at).to be_nil
    end
  end

  describe "#complete!" do
    it "keeps the variants, the counts and the location" do
      reading = request
      reading.claim!

      expect(reading.complete!(found(1, 2, product: 7, sku: "made-up-hero", level: [ 3, 5, 2 ]))).to be(true)

      expect(reading.reload).to have_attributes(state: "complete", products_count: 1, variants_count: 2, location_id: "gid://shopify/Location/11", location_name: "Main Warehouse", failure: nil)
      expect(reading.finished_at).to be_present
      expect(reading.items.order(:id).map { |item| item.attributes.except("id", "shop_inventory_reading_id") }).to eq([ 1, 2 ].map do |id|
        { "shopify_product_id" => "gid://shopify/Product/7", "handle" => "made-up-hero-7", "product_title" => "Made-up Saga - Hero 7 | 1:6 Resin Statue | by Example Studio",
          "vendor" => "Example Studio", "product_status" => "ACTIVE", "shopify_variant_id" => "gid://shopify/ProductVariant/#{id}", "position" => 1, "sku" => "made-up-hero",
          "options" => [ { "name" => "Title", "value" => "Default Title" } ], "inventory_policy" => "DENY", "tracked" => true,
          "inventory_item_id" => "gid://shopify/InventoryItem/#{id}", "stocked" => true, "available" => 3, "on_hand" => 5, "committed" => 2 }
      end)
      expect(described_class.current).to eq(reading)
    end

    it "replaces the reading before it, whose row stays without its variants" do
      first = read(1, 2)
      second = read(3)

      expect(first.reload).to have_attributes(state: "replaced", products_count: 2, variants_count: 2)
      expect(first.items.count).to eq(0)
      expect(ShopInventoryItem.pluck(:shop_inventory_reading_id, :shopify_variant_id)).to eq([ [ second.id, "gid://shopify/ProductVariant/3" ] ])
      expect(described_class.current).to eq(second)
    end

    it "keeps nothing of a reading that is no longer wanted, and leaves the complete one" do
      first = read(1)
      late = request(now: 1.hour.ago)
      late.claim!(now: 1.hour.ago)
      request

      expect(late.complete!(found(2, 3))).to be(false)

      expect(late.reload).to be_failed
      expect(ShopInventoryItem.pluck(:shop_inventory_reading_id).uniq).to eq([ first.id ])
      expect(described_class.current).to eq(first)
    end

    it "keeps a reading that finishes after its time, while nobody asked for the next one" do
      late = request(now: 1.hour.ago)
      late.claim!(now: 1.hour.ago)
      expect(late).to be_broken_off

      expect(late.complete!(found(2, 3))).to be(true)

      expect(described_class.current).to eq(late)
      expect(late.items.count).to eq(2)
    end

    it "keeps all of it or nothing" do
      first = read(1)
      reading = request
      reading.claim!
      twice = found(2)
      twice = twice.with(variants: twice.variants * 2)

      expect { reading.complete!(twice) }.to raise_error(ActiveRecord::RecordNotUnique)

      expect(reading.reload).to be_reading
      expect(first.reload).to be_complete
      expect(ShopInventoryItem.pluck(:shop_inventory_reading_id)).to eq([ first.id ])
    end

    it "takes a shop without a product for a complete reading" do
      expect(read).to have_attributes(state: "complete", products_count: 0, variants_count: 0)
    end
  end

  describe "#fail!" do
    it "says why, keeps nothing and leaves the complete reading as it is" do
      first = read(1)
      reading = request
      reading.claim!

      expect(reading.fail!("The shop's inventory was not read completely: #{'x' * 600}", error: Shopify::NotReadError.new("no"))).to be(true)

      expect(reading.reload).to have_attributes(state: "failed", error_class: "Shopify::NotReadError", products_count: nil)
      expect(reading.failure.length).to eq(500)
      expect(reading.items.count).to eq(0)
      expect([ described_class.current, described_class.last_failure, described_class.open ]).to eq([ first, reading, nil ])
      expect(reading.fail!("again")).to be(false)
      expect(first.fail!("never")).to be(false)
      expect(first.reload).to be_complete
    end

    it "is no longer the last failure once a later reading was complete" do
      request.tap(&:claim!).fail!("no")
      expect(described_class.last_failure).to be_present

      read(1)
      expect(described_class.last_failure).to be_nil
    end
  end

  it "shows a reading of the configured shop only" do
    reading = read(1)
    request.tap(&:claim!).fail!("no")
    waiting = request
    expect([ described_class.current, described_class.open, described_class.last_failure.failure ]).to eq([ reading, waiting, "no" ])

    ENV["SHOPIFY_SHOP_DOMAIN"] = "another-shop.myshopify.com"

    expect([ described_class.current, described_class.open, described_class.last_failure ]).to eq([ nil, nil, nil ])
  end

  it "is old a day after it was finished" do
    reading = read(1)

    expect(reading).not_to be_old
    expect(reading.old?(25.hours.from_now)).to be(true)
    expect(request).not_to be_old
  end

  describe ShopInventoryItem do
    it "is never changed once written" do
      item = read(1).items.sole

      expect { item.update!(available: 0) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it "knows the variants a 0 does not stop" do
      reading = request
      reading.claim!
      stub_shopify(shopify_ok(shop_inventory([
        inventory_variant(1), inventory_variant(2, policy: "CONTINUE"), inventory_variant(3, tracked: false), inventory_variant(4, policy: "CONTINUE", tracked: false, level: nil)
      ])))
      reading.complete!(Shopify::Inventory.new(client: shopify_client, location: ShopifyHelpers::STOCK_PLACE["id"]).call)

      expect(described_class.selling_without_stock.order(:id).map { |item| item.shopify_variant_id[/\d+\z/] }).to eq(%w[2 3 4])
      expect(reading.items.order(:id).map { |item| [ item.continues?, item.sells_without_stock? ] }).to eq([ [ false, false ], [ true, true ], [ false, true ], [ true, true ] ])
    end

    it "names a variant by its option values, and not at all where the product has no options" do
      reading = read(1, options: { "Edition" => "Regular", "Scale" => "1:6" })

      expect(reading.items.sole.option_values).to eq("Regular / 1:6")
      expect(read(2).items.sole.option_values).to be_nil
    end

    it "takes no number for a variant the location does not stock, and all three for one it does, by the database" do
      reading = read(1)
      row = reading.items.sole.attributes.except("id")
      insert = ->(changes) { described_class.transaction(requires_new: true) { described_class.insert_all!([ row.merge("shopify_variant_id" => "gid://shopify/ProductVariant/9").merge(changes) ]) } }

      expect { insert.call("stocked" => false) }.to raise_error(ActiveRecord::StatementInvalid, /stocked_has_its_numbers/)
      expect { insert.call("committed" => nil) }.to raise_error(ActiveRecord::StatementInvalid, /stocked_has_its_numbers/)
      expect { insert.call("inventory_policy" => "MAYBE") }.to raise_error(ActiveRecord::StatementInvalid, /policy_known/)
      expect { insert.call({}) }.not_to raise_error
    end
  end
end
