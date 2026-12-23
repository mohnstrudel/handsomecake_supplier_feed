require "rails_helper"

# What a product in the shop refers to, read from the shop and stored.
RSpec.describe Shopify::References do
  include ShopifyHelpers

  def refresh(overrides = {})
    stub_shop_references(overrides)
    described_class.refresh!(client: shopify_client)
  end

  describe ".refresh!" do
    it "stores locations, channels, languages, the shop's own metafield definitions, their entries, the selling plan groups and the search for the standard category" do
      reading = refresh

      expect(reading.counts).to eq(
        "location" => 1, "publication" => 2, "locale" => 4, "metafield_definition" => 10, "selling_plan_group" => 1,
        "entry: franchise" => 3, "entry: vendor_manufacturer" => 2, "entry: scale" => 2, "entry: edition" => 2,
        "entry: shopify--color-pattern" => 3, "entry: warehouse_location" => 3, "taxonomy_category" => 1
      )
      expect(ShopReference.count).to eq(34)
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

    # Review of #115: a reading that began before the import created an entry and commits after it must not take the entry's row away.
    it "keeps an entry the import added while the shop was being read, and lets the next reading decide about it" do
      refresh
      described_class.add_entry(type: "franchise", shop_id: "gid://shopify/Metaobject/980", handle: "added-before", name: "Added before the reading", now: 1.second.ago)
      # Only a row the import added is kept: any other row the reading lacks goes, whatever its time says.
      ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/981", handle: "read-later", name: "Read later", name_key: described_class.key("Read later"),
                            data: {}, read_at: 1.minute.from_now)
      added = false
      during = lambda do |variables|
        unless added
          added = true
          described_class.add_entry(type: "franchise", shop_id: "gid://shopify/Metaobject/990", handle: "sakamoto-days", name: "Sakamoto Days")
          described_class.add_entry(type: "franchise", shop_id: "gid://shopify/Metaobject/991", handle: "kaiju-no-8", name: "Kaiju No. 8", created: false)
        end
        shopify_ok({ "metaobjects" => ShopifyHelpers.page(ShopifyHelpers::REFERENCE_ENTRIES.fetch(variables["type"], [])) })
      end

      refresh("ReferenceMetaobjects" => during)

      franchises = -> { described_class.new.entries("franchise").map { |row| row.shop_id.split("/").last.to_i } }
      # The reading did not have them, and began before they were there: they stay. What was added before it began is the reading's to remove.
      expect(franchises.call).to contain_exactly(101, 102, 103, 990, 991)
      expect(ShopReference.find_by!(shop_id: "gid://shopify/Metaobject/990").data).to eq("created_by_import" => true)
      expect(ShopReference.find_by!(shop_id: "gid://shopify/Metaobject/991").data).to eq("created_by_import" => false)

      # The reading after it began after them: it brings them, or they are gone from the shop.
      refresh
      expect(franchises.call).to contain_exactly(101, 102, 103)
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

    # #115: the categories a person may file a franchise under are the shop's.
    it "names the categories of the shop: the choices of the category's definition, and without choices what the shop's products carry" do
      expect(references.categories).to eq([ "Anime and Manga", "Computer Games" ])

      ShopReference.find_by!(handle: "hsmc_meta.category").update!(data: { "type" => "single_line_text_field" })
      ShopReference.find_by!(name: "Deathnote").update!(data: { "categories" => { "Board Games" => 1, "Anime and Manga" => 1 } })
      expect(described_class.new.categories).to eq([ "Anime and Manga", "Board Games", "Computer Games" ])

      ShopReference.where(kind: "entry").find_each { |row| row.update!(data: row.data.except("categories", "category")) }
      expect(described_class.new.categories).to eq([])
      expect(described_class.new([]).categories).to eq([])
    end

    it "finds the entry of a franchise of the directory: the one it is linked to, else the one of its name, and none of another type" do
      linked = Franchise.new(name: "Another Name", shopify_metaobject_id: "gid://shopify/Metaobject/102")
      named = Franchise.new(name: "elden-ring")
      studio = Franchise.new(name: "Unknown", shopify_metaobject_id: "gid://shopify/Metaobject/201")

      expect(references.franchise_type).to eq("franchise")
      expect(references.franchise_entry(linked).name).to eq("Re:Zero")
      expect(references.franchise_entry(named).name).to eq("Elden Ring")
      expect(references.franchise_entry(studio)).to be_nil
      expect(described_class.new([]).franchise_entry(named)).to be_nil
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

  # Shopify's standard category of a new product (owner, 2026-12-11; #58):
  # Shopify's taxonomy, searched by the category's name, and only the one
  # category whose full name is exactly the owner's.
  describe "Shopify's standard category" do
    let(:full_name) { "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" }

    def searched(*pages_of_nodes)
      cursors = [ nil ] + Array.new(pages_of_nodes.size - 1) { |index| "c#{index + 1}" }
      { "ReferenceStandardCategory" => lambda { |variables|
        index = cursors.index(variables["after"])
        shopify_ok({ "taxonomy" => { "categories" => ShopifyHelpers.page(pages_of_nodes.fetch(index), more: index < pages_of_nodes.size - 1, cursor: cursors[index + 1]) } })
      } }
    end

    def category(id, name) = ShopifyHelpers.taxonomy_category(id, name)

    it "is the owner's choice by its full name: the ID is read, not written into the code" do
      expect(Shopify::ProductPlan::STANDARD_CATEGORY).to eq(full_name)
    end

    it "is searched by its own name and kept with its ID: only the category whose full name is exactly the owner's, not one that starts with it or has the word" do
      refresh

      search = shopify_requests.select { |body| Shopify::Document.name(body["query"]) == "ReferenceStandardCategory" }
      expect(search.map { |body| body["variables"] }).to eq([ { "search" => "Collectibles", "first" => 250, "after" => nil } ])
      row = described_class.new.standard_category
      expect(row).to have_attributes(kind: "taxonomy_category", shop_id: "gid://shopify/TaxonomyCategory/ae-2-2", name: full_name, data: { "search" => "Collectibles", "found" => 1 })
      expect(described_class.new.standard_category_search).to eq(row)
      expect(described_class.standard_category_searched?).to be(true)
    end

    it "is not found where no category has exactly the full name: the search is stored, the category is not" do
      refresh(searched([
        category("ae-2-2-1", "#{full_name} > Autographs"), category("x-1", full_name.downcase), category("x-2", "#{full_name} "),
        category("x-3", full_name.delete_suffix("s")), category("x-4", "Collectibles")
      ]))

      references = described_class.new
      expect(references.standard_category).to be_nil
      expect(references.standard_category_search).to have_attributes(
        shop_id: "taxonomy_category/#{full_name}", name: full_name, data: { "search" => "Collectibles", "found" => 0, "ids" => [] }
      )
      expect(described_class.standard_category_searched?).to be(true)
    end

    it "is none of several with the full name: which one is meant is not guessed" do
      refresh(searched([ category("ae-2-2", full_name), category("ae-9-9", full_name) ]))

      references = described_class.new
      expect(references.standard_category).to be_nil
      expect(references.standard_category_search.data).to eq(
        "search" => "Collectibles", "found" => 2, "ids" => %w[gid://shopify/TaxonomyCategory/ae-2-2 gid://shopify/TaxonomyCategory/ae-9-9]
      )
    end

    it "is found on any page of the search, and a search that does not end replaces nothing" do
      refresh(searched([ category("ae-2-2-1", "#{full_name} > Autographs") ], [ ShopifyHelpers::STANDARD_CATEGORY ]))
      expect(described_class.new.standard_category.shop_id).to eq("gid://shopify/TaxonomyCategory/ae-2-2")

      endless = ->(_) { shopify_ok({ "taxonomy" => { "categories" => ShopifyHelpers.page([], more: true, cursor: "again") } }) }
      expect { refresh("ReferenceStandardCategory" => endless) }.to raise_error(Shopify::Error, "The shop's list taxonomy.categories did not end after 40 pages.")
      expect(described_class.new.standard_category.shop_id).to eq("gid://shopify/TaxonomyCategory/ae-2-2")
    end

    it "is no reference of the shop: alone it is no reading, and it gives the references no age" do
      empty = {
        "ReferenceLocations" => shopify_ok({ "locations" => { "nodes" => [] } }), "ReferencePublications" => shopify_ok({ "publications" => { "nodes" => [] } }),
        "ReferenceLocales" => shopify_ok({ "shopLocales" => [] }), "ReferenceMetafieldDefinitions" => shopify_ok({ "metafieldDefinitions" => ShopifyHelpers.page([]) }),
        "ReferenceMetaobjectDefinitions" => shopify_ok({ "metaobjectDefinitions" => ShopifyHelpers.page([]) }),
        "ReferenceSellingPlanGroups" => shopify_ok({ "sellingPlanGroups" => { "nodes" => [] } })
      }
      refresh(empty)

      references = described_class.new
      expect(ShopReference.pluck(:kind)).to eq(%w[taxonomy_category])
      expect(references).to be_empty
      expect(references.read_at).to be_nil
      expect(described_class.read_at).to be_nil
      expect(references.standard_category.shop_id).to eq("gid://shopify/TaxonomyCategory/ae-2-2")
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
    expect(references.standard_category_search).to be_nil
    expect(described_class.standard_category_searched?).to be(false)
  end
end
