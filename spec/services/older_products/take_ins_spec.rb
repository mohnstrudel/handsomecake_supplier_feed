require "rails_helper"

# How far a product is on its way to being taken in for its stock (#51),
# what a person's words are saved for, and what the job does with them.
RSpec.describe OlderProducts::TakeIns do
  let(:supplier) { create(:fnc_supplier) }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 24, 10, 5)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  def stage_of(name) = take_ins(supplier)[older_id(name)].then { |row| [ row.stage, row.why ].compact }
  def read(*names)
    names.each { |name| stub_fnc_product(name) }
    ask_for(supplier, *names)
    read_portion(supplier)
  end

  describe "the stages" do
    it "goes from the card to the link, and ends with the product no longer standing here" do
      older_products("messmer", "yagami", "ruri", supplier: supplier)
      expect(%w[messmer yagami ruri].map { |name| stage_of(name) }).to all(eq([ "to_read" ]))

      ask_for(supplier, "messmer", "ruri")
      expect(%w[messmer yagami ruri].map { |name| stage_of(name) }).to eq([ [ "asked" ], [ "to_read" ], [ "asked" ] ])

      %w[messmer ruri].each { |name| stub_fnc_product(name) }
      read_portion(supplier)
      expect(%w[messmer ruri].map { |name| stage_of(name) }).to eq([ [ "to_confirm" ], [ "to_pair" ] ])

      confirm_shown(supplier, "messmer")
      expect(stage_of("messmer")).to eq([ "under_way" ])
      travel(StockTakeIn::WAIT + 1.minute)
      expect(stage_of("messmer")).to eq([ "to_confirm" ])
    end

    it "stands first where something sells, then by title" do
      older_products("yagami", "messmer", supplier: supplier)
      ShopInventoryItem.where(shopify_product_id: older_id("messmer")).update_all(available: 0)
      expect(take_ins(supplier).rows.map(&:id)).to eq([ older_id("yagami"), older_id("messmer") ])
      expect(take_ins(supplier).counts).to include("to_read" => 2, "asked" => 0)
    end

    it "says why one cannot be taken in here" do
      older_products("messmer", "yagami", "ruri", supplier: supplier)
      CatalogCard.find_by!(external_id: fnc_id("messmer")).update!(thumbnail_url: picture_of(fnc_id("messmer"), nil))
      create(:product, supplier: supplier, external_id: fnc_id("yagami"), delisted_at: 1.day.ago)
      create(:prepared_product, supplier_product: create(:product, :published, supplier: supplier, external_id: fnc_id("ruri")))

      expect(%w[messmer yagami ruri].map { |name| stage_of(name) }).to eq([ [ "not_possible", "may_be_new" ], [ "not_possible", "gone" ], [ "not_possible", "prepared" ] ])
    end

    it "takes no listing for old because its page was never read" do
      older_products("messmer", supplier: supplier)
      create(:product, supplier: supplier, external_id: fnc_id("messmer"), first_picture_at: nil, extraction_status: "pending", published_at: nil)
      expect(stage_of("messmer")).to eq([ "not_possible", "may_be_new" ])
    end
  end

  describe "a person's word" do
    before { older_products("messmer", "yagami", "ruri", supplier: supplier) }

    it "is taken only for what the page showed" do
      seen = shown_now(supplier, "messmer")
      expect(take_in_requests(supplier).confirm(seen, {})).to have_attributes(saved: [], changed: 1)
      expect(take_in_requests(supplier).read(seen.transform_values { "another" })).to have_attributes(saved: [], changed: 1)
      expect(take_in_requests(supplier).read({ "gid://shopify/Product/999" => "x" })).to have_attributes(saved: [], changed: 1)
      expect(StockTakeIn.count).to eq(0)

      expect(take_in_requests(supplier).read(seen).saved.sole).to have_attributes(state: "asked", units: 5, requested_by: "owner@example.com", card_external_id: fnc_id("messmer"))
      expect(take_in_requests(supplier).read(seen)).to have_attributes(saved: [], changed: 1)
    end

    it "is another once a variant of the listing or of the shop is" do
      read("yagami")
      seen = shown_now(supplier, "yagami")
      ProductVariant.first.update!(name: "Another")
      expect(take_in_requests(supplier).confirm(seen, {})).to have_attributes(saved: [], changed: 1)

      seen = shown_now(supplier, "yagami")
      ShopInventoryItem.where(shopify_variant_id: variant_id("yagami")).update_all(sku: "another")
      expect(take_in_requests(supplier).confirm(seen, {})).to have_attributes(saved: [], changed: 1)
    end

    it "can be another than what code found, also where code was certain" do
      read("yagami")
      small, large = chosen_now(supplier, "yagami").fetch(older_id("yagami")).values_at(variant_id("yagami", 0), variant_id("yagami", 1))
      expect(stage_of("yagami")).to eq([ "to_confirm" ])
      ask = confirm_shown(supplier, "yagami", choices: { older_id("yagami") => { variant_id("yagami", 0) => large, variant_id("yagami", 1) => small } }).saved.sole
      expect(ask.pairs).to eq(variant_id("yagami", 0) => large, variant_id("yagami", 1) => small)
      expect(take_in_requests(supplier).confirm(shown_now(supplier, "yagami"), {}).saved).to be_empty
    end

    it "is refused where nothing was chosen, also where code was certain" do
      read("yagami")
      expect(take_in_requests(supplier).confirm(shown_now(supplier, "yagami"), {}).refused.values).to eq([ :open ])
    end

    describe "where the pairs are not certain" do
      let(:keys) { Product.sole.variants.order(:position).pluck(:variant_key) }

      before { read("ruri") }

      def confirm(first, second) = take_in_requests(supplier).confirm(shown_now(supplier, "ruri"), { older_id("ruri") => { variant_id("ruri", 0) => first, variant_id("ruri", 1) => second }.compact })

      it "wants a choice for every variant, one listing's variant for one of the shop's, and at least one pair" do
        { [ keys.first, nil ] => :open, [ keys.first, "" ] => :open, [ keys.first, "made-up" ] => :unknown, [ keys.first, keys.first ] => :twice, %w[leave leave] => :none }.each do |chosen, why|
          expect(confirm(*chosen).refused.values).to eq([ why ])
        end
        expect(ask_of("ruri")).to be_read
        expect(confirm(*keys).saved.sole.pairs).to eq(variant_id("ruri", 0) => keys.first, variant_id("ruri", 1) => keys.last)
      end

      it "leaves a variant to the shop, and links the other" do
        ask = confirm(keys.first, "leave").saved.sole
        StockTakeInJob.perform_now([ ask.id ], ShopifyHelpers::SHOP)
        expect(ShopVariant.pluck(:shopify_variant_id)).to eq([ variant_id("ruri", 0) ])
        expect(PreparedVariant.count).to eq(2)
      end
    end
  end

  describe "the job" do
    before do
      older_products("messmer", "yagami", supplier: supplier)
      read("messmer", "yagami")
      @asks = confirm_shown(supplier, "messmer", "yagami").saved
    end

    def in_shop(name) = shop.products.fetch(older_id(name))
    def run(domain: ShopifyHelpers::SHOP) = StockTakeInJob.perform_now(@asks.map(&:id), domain)

    it "goes on with the others where one breaks off with an error nobody foresaw" do
      broken = @asks.max_by(&:units)
      allow(Shopify::ProductState).to receive(:read).and_call_original
      allow(Shopify::ProductState).to receive(:read).with(broken.shopify_product_id, any_args).and_raise(ActiveRecord::RecordNotFound)
      run
      expect(broken.reload).to have_attributes(state: "refused", problem: "not_possible")
      expect((@asks - [ broken ]).map { |ask| ask.reload.state }).to all(eq("taken_in")).and be_present
    end

    it "links each once, sends queries only and starts no other job" do
      expect { 2.times { run } }.not_to have_enqueued_job
      expect(@asks.map { |ask| ask.reload.state }).to all(eq("taken_in"))
      expect([ ShopProduct.count, PreparedProduct.count, ImportDecision.count ]).to eq([ 2, 2, 2 ])
      expect(shop.mutations).to be_empty
    end

    it "links nothing where the shop's product is not what the page showed, and the others all the same" do
      { "title" => ->(product) { product["title"] = "Another" }, "SKU" => ->(product) { product["variants"]["nodes"].first["sku"] = "another" },
        "options" => ->(product) { product["variants"]["nodes"].first["selectedOptions"] = [ { "name" => "Edition", "value" => "Deluxe" } ] },
        "variants" => ->(product) { product["variants"]["nodes"] << product["variants"]["nodes"].first.merge("id" => "gid://shopify/ProductVariant/9") } }.each_value do |change|
        shop.products[older_id("messmer")] = older_in_shop("messmer")
        change.call(in_shop("messmer"))
        ask_of("messmer").update!(state: "confirmed", problem: nil, finished_at: nil)
        run
        expect(ask_of("messmer")).to have_attributes(state: "refused", problem: "shop_changed")
      end
      expect(ask_of("yagami")).to be_taken_in
      expect(ShopProduct.pluck(:shopify_product_id)).to eq([ older_id("yagami") ])
      expect(PreparedProduct.count).to eq(1)
    end

    it "says of each what kept it from being linked" do
      shop.products.delete(older_id("messmer"))
      ProductVariant.where(product: Product.find_by(external_id: fnc_id("yagami"))).first.destroy!
      run
      expect([ ask_of("messmer").problem, ask_of("yagami").problem ]).to eq(%w[shop_missing listing_changed])
      expect(ShopProduct.count).to eq(0)
    end

    it "links nothing where a variant of the listing says something else by then: its options, its scale, or the listing's scale" do
      variant = Product.find_by(external_id: fnc_id("yagami")).variants.order(:position).first
      { "options" => -> { variant.update_columns(options: { "Size" => "1:4" }) }, "scale" => -> { variant.update_columns(scale: "1:4") },
        "name" => -> { variant.update_columns(name: "Another") }, "listing's scale" => -> { variant.product.update_columns(scale: "1:12") } }.each do |what, change|
        ProductVariant.transaction do
          change.call
          run
          expect(ask_of("yagami").problem).to eq("listing_changed"), what
          raise ActiveRecord::Rollback
        end
      end
      run
      expect(ask_of("yagami")).to be_taken_in
    end

    it "links nothing of another shop, of a shop it cannot ask, or of a listing that is gone" do
      run(domain: "another.myshopify.com")
      expect(@asks.map { |ask| ask.reload.problem }).to all(eq("shop_not_asked"))

      @asks.each { |ask| ask.update!(state: "confirmed", problem: nil, finished_at: nil) }
      Product.find_by(external_id: fnc_id("yagami")).update!(delisted_at: Time.current)
      shop.respond("ProductState", status: 500, body: "")
      run
      expect([ ask_of("messmer").problem, ask_of("yagami").problem ]).to eq(%w[shop_not_asked listing_gone])
      expect(PreparedProduct.count).to eq(0)
    end

    it "makes nothing where one of the parts is refused: no prepared product is left behind" do
      other = stocked_product(skus: [ "made-up" ])
      other.shop_product.shop_variants.sole.update!(inventory_item_id: "gid://shopify/InventoryItem/#{variant_number('yagami', 1)}")
      run
      expect(ask_of("yagami")).to have_attributes(state: "refused", problem: "not_possible")
      expect(PreparedProduct.joins(:sources).where(prepared_product_sources: { product_id: Product.find_by(external_id: fnc_id("yagami")).id })).to be_empty
    end
  end

  describe "the decision" do
    let(:prepared) do
      older_products("messmer", supplier: supplier)
      taken_in("messmer", supplier: supplier).sole
    end

    def decide = Imports::Decisions.new(prepared.reload, by: "owner@example.com")

    it "is refused for a listing the import works on" do
      listing = create(:product, :published, supplier: supplier)
      create(:product_variant, product: listing)
      worked = create(:prepared_product, supplier_product: listing)
      create(:prepared_variant, prepared_product: worked)
      pairs = [ { id: "gid://shopify/ProductVariant/1", item: "gid://shopify/InventoryItem/1", sku: nil, key: listing.variants.sole.variant_key } ]
      expect { Imports::Decisions.new(worked, by: "x").take_in_for_stock("gid://shopify/Product/5", title: "x", pairs: pairs) }.to raise_error(Imports::Error, /prepares this listing/)
      expect(worked.reload.hold).to be_nil
    end

    it "is not turned into a pause or an exclusion, and a release makes it an ordinary product" do
      expect { decide.pause("x") }.to raise_error(Imports::Error, /for its stock alone/)
      expect { decide.exclude("x") }.to raise_error(Imports::Error, /for its stock alone/)
      decide.release
      expect(prepared.reload).to have_attributes(hold: nil, held?: false)
      expect(prepared.shop_product.shop_variants.count).to eq(1)
    end

    it "is undone before the take-over by removing the link: the product stands on the page again and can be taken in anew" do
      decide.unlink_shop_product
      expect(prepared.reload).to be_stock_only
      expect(stage_of("messmer")).to eq([ "to_confirm" ])
      expect(taken_in_again).to eq(prepared)
      expect(ShopVariant.count).to eq(1)
    end

    it "is linked anew on the page alone once its link was removed, or like any other after a release: no link without pairs" do
      prepared
      decide.unlink_shop_product
      expect { decide.link_shop_product(older_id("messmer"), title: "x", basis: "title") }.to raise_error(Imports::Error, /"Take in for the stock".*press "Release"/m)
      expect(ShopProduct.count).to eq(0)
      decide.release
      expect(decide.link_shop_product(older_id("messmer"), title: "x", basis: "title")).to be_truthy
    end

    def taken_in_again
      ask = confirm_shown(supplier, "messmer").saved.sole
      StockTakeInJob.perform_now([ ask.id ], ShopifyHelpers::SHOP)
      ShopProduct.sole.prepared_product
    end
  end
end
