require "rails_helper"

# What a product in the shop refers to, read from the shop and stored.
RSpec.describe Shopify::References do
  include ShopifyHelpers

  def refresh(overrides = {})
    stub_shop_references(overrides)
    described_class.refresh!(client: shopify_client)
  end

  describe ".refresh!" do
    it "stores locations, channels, languages, the shop's own metafield definitions, their entries and the selling plan groups" do
      reading = refresh

      expect(reading.counts).to eq(
        "location" => 1, "publication" => 2, "locale" => 4, "metafield_definition" => 10, "selling_plan_group" => 1,
        "entry: franchise" => 3, "entry: vendor_manufacturer" => 2, "entry: scale" => 2, "entry: edition" => 2,
        "entry: shopify--color-pattern" => 3, "entry: warehouse_location" => 3
      )
      expect(ShopReference.count).to eq(33)
      expect(ShopReference.pluck(:read_at).uniq).to eq([ reading.read_at ])
    end

    it "sends queries only" do
      refresh

      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "reads only the entries a metafield of the shop points to, and no metafield of another namespace" do
      refresh

      expect(shopify_requests.filter_map { |body| body.dig("variables", "type") }).not_to include("background_images")
      expect(ShopReference.where(kind: "metafield_definition").pluck(:handle)).to all(start_with("hsmc_meta."))
    end

    it "reads every page of a list" do
      pages = { nil => [ ShopifyHelpers.entry(201, "dragon-studio", "Dragon Studio") ], "c1" => [ ShopifyHelpers.entry(202, "prime-1-studio", "Prime 1 Studio") ] }
      refresh("ReferenceMetaobjects" => lambda { |variables|
        next shopify_ok({ "metaobjects" => ShopifyHelpers.page(ShopifyHelpers::REFERENCE_ENTRIES.fetch(variables["type"])) }) unless variables["type"] == "vendor_manufacturer"

        shopify_ok({ "metaobjects" => ShopifyHelpers.page(pages.fetch(variables["after"]), more: variables["after"].nil?, cursor: "c1") })
      })

      expect(described_class.new.entries("vendor_manufacturer").map(&:name)).to eq([ "Dragon Studio", "Prime 1 Studio" ])
    end

    it "refuses a list that does not end instead of storing a part of it" do
      refresh
      endless = ->(_) { shopify_ok({ "metaobjects" => ShopifyHelpers.page([ ShopifyHelpers.entry(999, "x", "X") ], more: true, cursor: "again") }) }

      expect { refresh("ReferenceMetaobjects" => endless) }.to raise_error(Shopify::Error, /did not end/)
      expect(described_class.new.entries("franchise").map(&:name)).to include("Elden Ring")
    end

    it "replaces the rows: an entry the shop no longer has is gone, a renamed one keeps its ID" do
      refresh
      renamed = ->(variables) {
        entries = variables["type"] == "edition" ? [ ShopifyHelpers.entry(401, "regular", "Standard") ] : ShopifyHelpers::REFERENCE_ENTRIES.fetch(variables["type"])
        shopify_ok({ "metaobjects" => ShopifyHelpers.page(entries) })
      }
      later = 1.hour.from_now
      travel_to(later) { refresh("ReferenceMetaobjects" => renamed) }

      references = described_class.new
      expect(references.entries("edition").map { |row| [ row.shop_id, row.name ] }).to eq([ [ "gid://shopify/Metaobject/401", "Standard" ] ])
      # Against the moment the reading was made at, not against a clock that kept running.
      expect(references.read_at).to be_within(1.second).of(later)
    end

    it "keeps what was stored when the shop cannot be read" do
      refresh
      before = ShopReference.order(:id).pluck(:shop_id, :read_at)

      expect { refresh("ReferenceLocales" => shopify_denied("shopLocales", "read_locales")) }.to raise_error(Shopify::AccessDeniedError)
      expect(ShopReference.order(:id).pluck(:shop_id, :read_at)).to eq(before)
    end
  end

  describe "what was read" do
    subject(:references) { described_class.new }

    before { refresh }

    it "finds an entry by its name however it is written, and by its handle" do
      expect(references.entry("franchise", "re zero").shop_id).to eq("gid://shopify/Metaobject/102")
      expect(references.entry("scale", "1:6").handle).to eq("sixth-scale")
      expect(references.entry("franchise", "Bloodborne")).to be_nil
      expect(references.entry("franchise", " ")).to be_nil
      expect(references.entry_by_handle("warehouse_location", "warehouse-china").name).to eq("Released in China")
      expect(references.entry_by_id("gid://shopify/Metaobject/201").name).to eq("Dragon Studio")
    end

    it "takes the entry with the plain handle when the shop has a name twice" do
      expect(references.entry("shopify--color-pattern", "Purple").handle).to eq("purple")
    end

    it "does not look for a scale among the editions" do
      expect(references.entry("edition", "1:6")).to be_nil
    end

    it "knows which entries a metafield takes" do
      expect(references.definition("scale").data).to include("type" => "list.metaobject_reference", "points_to" => "scale")
      expect(references.definition("color").data["points_to"]).to eq("shopify--color-pattern")
      expect(references.definition("release_date").data).to eq("type" => "date")
      expect(references.definition("category").data["choices"]).to eq([ "Anime and Manga", "Computer Games" ])
      expect(references.definition("packed_size")).to be_nil
    end

    it "knows the category the shop's products of a franchise carry, when more than half of them agree" do
      expect(references.entry("franchise", "Elden Ring").data).to eq("categories" => { "Computer Games" => 2, "Anime and Manga" => 1 }, "category" => "Computer Games")
      expect(references.entry("franchise", "Re:Zero").data["category"]).to eq("Anime and Manga")
      expect(references.entry("franchise", "Deathnote").data).to eq("categories" => { "Anime and Manga" => 1, "Computer Games" => 1 })
      expect(references.entry("scale", "1:6").data).to eq({})
    end

    it "names the sales channels as a person knows them" do
      expect(references.publications.map(&:name)).to eq([ "Online Store", "Shop" ])
    end

    it "translates into the published languages other than the primary one" do
      expect(references.primary_locale).to eq("en")
      expect(references.translation_locales).to eq(%w[de fr])
    end

    it "knows that the selling plan group belongs to another app" do
      expect(references.selling_plan_group("partial payments").data).to include("app" => "Seal Subscriptions", "own" => false)
    end

    it "knows a group this app created as its own" do
      refresh("ReferenceSellingPlanGroups" => ->(_) { shopify_ok({ "sellingPlanGroups" => { "nodes" => [ ShopifyHelpers::SEAL_GROUP ] } }) })

      expect(described_class.new.selling_plan_group("Partial Payments").data["own"]).to be(true)
    end
  end

  describe "#stock_location" do
    def locations(*nodes) = { "ReferenceLocations" => shopify_ok({ "locations" => { "nodes" => nodes } }) }
    def location(id, **changes) = { "id" => "gid://shopify/Location/#{id}", "name" => "Location #{id}", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false }.merge(changes.stringify_keys)

    it "is the one active location of the shop's own" do
      refresh(locations(location(1), location(2, isActive: false), location(3, isFulfillmentService: true)))

      expect(described_class.new.stock_location.shop_id).to eq("gid://shopify/Location/1")
    end

    it "is not guessed among several" do
      refresh(locations(location(1), location(2)))

      expect(described_class.new.stock_location).to be_nil
    end
  end

  it "has nothing and no age before the first reading" do
    references = described_class.new

    expect(references).to be_empty
    expect(references.read_at).to be_nil
    expect(references.stock_location).to be_nil
    expect(references.translation_locales).to eq([])
  end
end
