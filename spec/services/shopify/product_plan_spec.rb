require "rails_helper"

# What a prepared product would be in the shop, and what stands in the way.
RSpec.describe Shopify::ProductPlan do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # The stand-in shop read into the database, and a product prepared
  # against its entries (#73: a variant's edition and colour are the shop's).
  def prepared_product(shop: {}, **changes)
    read_shop_references(shop)
    prepared = prepare(supplier_listing(**attributes, **changes)).prepared
    shopify_requests.clear
    prepared.reload
  end

  def plan_for(prepared, **options) = described_class.call(prepared, **options)
  def codes_of(problems) = problems.map(&:code)
  def metafield(plan, key) = plan.metafields.detect { |field| field["key"] == key }

  describe "a product that is ready" do
    let(:prepared) { prepared_product }
    let(:plan) { plan_for(prepared) }

    it "is a draft with the shop's tag and template, and nothing blocks it" do
      expect(prepared.state).to eq("ready")
      expect(plan).not_to be_blocked
      expect(plan.product).to include(
        "title" => "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio", "vendor" => "Dragon Studio",
        "tags" => [ "SMM" ], "templateSuffix" => "free-shipping-product", "status" => "DRAFT", "productType" => "Collectibles > Video Games > Figurines"
      )
      expect(plan.product["descriptionHtml"]).to start_with("<h3>").and include("<p>")
    end

    it "has one variant without options: SKU, price and cost as decimals in text, tracked stock of two that cannot be oversold" do
      variant = prepared.variants.first

      expect(plan.variants).to eq([ {
        "key" => variant.variant_key, "name" => "Regular / 1:6", "sku" => "dragon-studio-messmer",
        "price" => "#{variant.price_eur.to_i}.00", "cost" => variant.cost_per_item_eur.round(2).to_s("F").then { |text| text.sub(/\.(\d)\z/, '.\10') },
        "options" => {}, "attributes" => { "edition" => "Regular", "scale" => "1:6" },
        "tracked" => true, "inventoryPolicy" => "DENY", "weight" => 0, "quantity" => 2
      } ])
      expect(plan.variants.first.values_at("price", "cost")).to all(match(/\A\d+\.\d{2}\z/))
      expect(plan.stock_location).to eq("id" => "gid://shopify/Location/11", "name" => "Main Warehouse")
    end

    it "points every reference at the shop's own entry, read from the shop" do
      expect(plan.metafields.to_h { |field| [ field["key"], field.values_at("type", "value") ] }).to eq(
        "franchise" => [ "metaobject_reference", "gid://shopify/Metaobject/101" ],
        "manufacturer" => [ "metaobject_reference", "gid://shopify/Metaobject/201" ],
        "scale" => [ "list.metaobject_reference", [ "gid://shopify/Metaobject/301" ] ],
        "edition" => [ "list.metaobject_reference", [ "gid://shopify/Metaobject/401" ] ],
        "warehouse_location" => [ "metaobject_reference", "gid://shopify/Metaobject/601" ],
        "release_date" => [ "date", prepared.release_date.iso8601 ],
        "edition_size" => [ "single_line_text_field", "199" ],
        "category" => [ "single_line_text_field", "Computer Games" ]
      )
      expect(plan.metafields.map { |field| field["namespace"] }.uniq).to eq([ "hsmc_meta" ])
    end

    it "hands on the approved images, in order, at the supplier's URL" do
      expect(plan.media.map { |image| image["url"] }).to eq(prepared.approved_images.map { |image| image.product_image.original_url })
      expect(plan.media.size).to eq(2)
    end

    it "is translated into the shop's published languages: the title by rule, the text as prepared" do
      expect(plan.translations.map { |translation| translation.values_at("locale", "title") }).to eq([
        [ "de", "Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio" ],
        [ "fr", "Elden Ring - Messmer | Statue en résine 1:6 | par Dragon Studio" ]
      ])
      expect(plan.translations.map { |translation| translation["descriptionHtml"] }).to all(start_with("<h3>"))
    end

    it "goes to every sales channel the shop has" do
      expect(plan.publications).to eq([ { "id" => "gid://shopify/Publication/21", "name" => "Online Store" }, { "id" => "gid://shopify/Publication/22", "name" => "Shop" } ])
    end

    it "names the instalment plan of a pre-order and says that it is Seal's: the product gets into it through Seal's API" do
      expect(plan.selling_plan).to eq(
        "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments", "app" => "Seal Subscriptions", "assignable" => false, "via" => "seal"
      )
      expect(plan.notes.map { |problem| [ problem.code, problem.detail ] }).to eq([
        [ "selling_plan_through_seal", "\"Partial Payments\" belongs to Seal Subscriptions: the product is added to it through Seal's API, not Shopify's." ]
      ])
    end

    it "knows no way into a group of an app it does not know, and can assign a group of its own" do
      foreign = { "ReferenceSellingPlanGroups" => lambda { |variables|
        shopify_ok({ "sellingPlanGroups" => { "nodes" => variables["query"] ? [ ShopifyHelpers::SEAL_GROUP.merge("appId" => "Other App") ] : [] } })
      } }
      product = prepared_product(shop: foreign)
      plan = plan_for(product)

      expect(plan.selling_plan).to include("assignable" => false, "via" => nil)
      expect(codes_of(plan.notes)).to eq(%w[selling_plan_by_hand])

      ShopReference.where(kind: "selling_plan_group").find_each { |group| group.update!(data: group.data.merge("own" => true)) }
      plan = plan_for(product)

      expect(plan.selling_plan).to include("assignable" => true, "via" => "shopify")
      expect(plan.notes).to be_empty
    end

    it "sends nothing and writes nothing" do
      prepared
      before = [ ShopReference.count, PreparedProduct.maximum(:updated_at), PreparedVariant.maximum(:updated_at) ]

      plan

      expect(shopify_requests).to be_empty
      expect([ ShopReference.count, PreparedProduct.maximum(:updated_at), PreparedVariant.maximum(:updated_at) ]).to eq(before)
    end

    it "can be written as JSON" do
      json = JSON.parse(JSON.generate(plan.as_json))

      expect(json).to include("prepared_id" => prepared.id, "target" => nil, "problems" => [ a_hash_including("code" => "selling_plan_through_seal", "blocks" => false) ])
      expect(json["variants"].first["price"]).to be_a(String)
    end
  end

  describe "variants" do
    it "get the options they differ in, and one entry of the shop per value" do
      prepared = prepared_product(scale: "1:4, 1:6", variants: [
        { variant_key: "regular", options: { "Edition" => "Regular", "Scale" => "1/6" }, full_price: BigDecimal("300"), dimensions: { "height" => 33, "width" => 11, "depth" => 11, "unit" => "cm" } },
        { variant_key: "naughty", options: { "Edition" => "Naughty", "Scale" => "1/4 Scale" }, full_price: BigDecimal("520"), dimensions: { "height" => 50.5, "unit" => "cm" } }
      ])
      plan = plan_for(prepared)

      expect(plan).not_to be_blocked
      expect(plan.variants.map { |variant| variant["options"] }).to eq([ { "Edition" => "Regular", "Scale" => "1:6" }, { "Edition" => "Naughty", "Scale" => "1:4" } ])
      expect(metafield(plan, "scale")).to include("value" => %w[gid://shopify/Metaobject/301 gid://shopify/Metaobject/302], "shows" => "1:6, 1:4")
      expect(metafield(plan, "edition")["value"]).to eq(%w[gid://shopify/Metaobject/401 gid://shopify/Metaobject/402])
      # Written as the shop's products have it.
      expect(metafield(plan, "dimensions")["value"]).to eq("Regular 1:6: H33 W11 D11 cm | Naughty 1:4: H50.5 cm")
      expect(plan.variants.map { |variant| variant["attributes"] }).to eq([ { "edition" => "Regular", "scale" => "1:6" }, { "edition" => "Naughty", "scale" => "1:4" } ])
      expect(plan.translations.first["options"]).to eq("Edition" => "Edition", "Scale" => "Maßstab")
      expect(plan.translations.last["options"]).to eq("Edition" => "Édition", "Scale" => "Échelle")
    end

    # #117: what a variant's letter stands for, as a list after the features.
    describe "that hold a letter" do
      let(:lettered) do
        read_shop_references
        store_shop_values(editions: %w[A B])
        prepare(supplier_listing(**attributes, variants: [
          { variant_key: "a", name: "A: Tokomaki", options: { "Version" => "A: Tokomaki" }, full_price: BigDecimal("300") },
          { variant_key: "b", name: "B: Sufolaki", options: { "Version" => "B: Sufolaki" }, full_price: BigDecimal("300") }
        ])).prepared.reload
      end
      let(:block) { "<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>" }

      it "say what the letters stand for at the end of the description, in every language under its heading" do
        plan = plan_for(lettered)

        expect(plan).not_to be_blocked
        expect(plan.variants.map { |variant| variant["attributes"]["edition"] }).to eq(%w[A B])
        expect(plan.product["descriptionHtml"]).to start_with("<h3>").and end_with("<h4>Versions</h4>\n#{block}")
        expect(plan.translations.map { |translation| translation["descriptionHtml"] }).to match([ end_with("<h4>Versionen</h4>\n#{block}"), end_with("<h4>Versions</h4>\n#{block}") ])
        # The description itself is what it was: the lines live beside it.
        expect(lettered.copy.to_s + lettered.translations.to_s).not_to include("Tokomaki")
      end

      it "send a person's line, no line for a letter nobody explained, and none once the letter is gone" do
        Imports::Decisions.new(lettered, by: "owner@example.com").correct_version_lines("A" => "Tokomaki <the elder>", "B" => "")

        expect(plan_for(lettered.reload).product["descriptionHtml"]).to end_with("<h4>Versions</h4>\n<ul>\n  <li>A: Tokomaki &lt;the elder&gt;</li>\n</ul>")

        lettered.variants.each { |variant| variant.update_columns(edition: variant.edition == "A" ? "Regular" : "Deluxe") }
        expect(plan_for(lettered.reload).product["descriptionHtml"]).not_to include("Versions", "Tokomaki")
      end

      it "change the plan's digest with a line: a dry run older than a changed line is no basis for a write" do
        before = plan_for(lettered).digest
        Imports::Decisions.new(lettered, by: "owner@example.com").correct_version_lines("B" => "Sufolaki, the younger")

        expect(plan_for(lettered.reload).digest).not_to eq(before)
      end
    end

    it "leave the description of a product without a letter as it was: no list, no heading" do
      prepared = prepared_product
      plan = plan_for(prepared)

      expect(plan.product["descriptionHtml"]).to eq(Imports::DescriptionHtml.render(prepared.copy))
      expect(plan.product["descriptionHtml"]).not_to include("Versions")
    end

    it "are stopped by an edition the shop does not have: none is created" do
      # Proposed from an earlier reading of the shop; the entry is gone since.
      store_shop_values(editions: %w[Regular Deluxe])
      prepared = prepare(supplier_listing(**attributes, variants: [
        { variant_key: "regular", options: { "Edition" => "Regular" } }, { variant_key: "deluxe", options: { "Edition" => "Deluxe Version" } }
      ])).prepared
      read_shop_references
      plan = plan_for(prepared.reload)

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([
        [ "edition_not_in_shop", "The shop has no edition \"Deluxe\" (edition). Entries are not created automatically." ]
      ])
      expect(metafield(plan, "edition")["value"]).to eq(%w[gid://shopify/Metaobject/401])
    end

    it "need a value for an option another variant has" do
      # Code proposes a colour for all variants or none (#73): a person set this one.
      prepared = prepared_product(variants: [ { variant_key: "plain", options: {} }, { variant_key: "pink", options: { "Color" => "Pink" } } ])
      Imports::Decisions.new(prepared, by: "owner@example.com").correct_variant(prepared.variants.second, "color" => "Pink")
      plan = plan_for(prepared.reload)

      expect(prepared.variants.map(&:color)).to eq([ nil, "Pink" ])
      # The import reports the missing colour itself (variant_values_missing), and the plan as before.
      expect(codes_of(plan.blockers)).to eq(%w[not_ready option_value_missing])
      expect(metafield(plan, "color")).to include("value" => %w[gid://shopify/Metaobject/501], "shows" => "Pink")
    end
  end

  describe "what stands in the way" do
    it "is the state of the product, and then there is no plan" do
      prepared = prepared_product
      Imports::Decisions.new(prepared, by: "owner@example.com").exclude("Not for us.")
      plan = plan_for(prepared.reload)

      expect(codes_of(plan.blockers)).to eq(%w[on_hold not_ready])
      expect(plan.blockers.last.detail).to eq("The prepared product is in state \"excluded\": manual_exclusion.")
      expect(plan).to have_attributes(product: nil, variants: [], metafields: [], media: [], publications: [])
    end

    it "is a pause, although the plan is shown" do
      prepared = prepared_product
      Imports::Decisions.new(prepared, by: "owner@example.com").pause("Wait for the supplier.")
      plan = plan_for(prepared.reload)

      expect(codes_of(plan.blockers)).to eq(%w[on_hold])
      expect(plan.product).to include("title" => "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "is a product a person still has to look at, although the plan is shown" do
      prepared = prepared_product
      Imports::Decisions.new(prepared, by: "owner@example.com").flag("Check the pose.")
      plan = plan_for(prepared.reload)

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [ "not_ready", "The prepared product is in state \"review\": manual_review." ] ])
      expect(plan.variants.size).to eq(1)
    end

    it "is a franchise the shop does not have" do
      without = { "ReferenceMetaobjects" => lambda { |variables|
        entries = ShopifyHelpers::REFERENCE_ENTRIES.fetch(variables["type"]).reject { |entry| entry["displayName"] == "Elden Ring" }
        shopify_ok({ "metaobjects" => ShopifyHelpers.page(entries) })
      } }
      plan = plan_for(prepared_product(shop: without))

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [ "franchise_not_in_shop", "\"Elden Ring\" is not a franchise entry of the shop." ] ])
      expect(metafield(plan, "franchise")).to be_nil
    end

    it "is not a studio the shop does not have: that entry, and no other kind, is created with the product" do
      plan = plan_for(prepared_product(studio: "Cloudlslet Studio"))

      expect(plan).not_to be_blocked
      expect(plan.notes.map { |problem| [ problem.code, problem.detail ] }).to include(
        [ "studio_to_create", "\"Cloudlslet Studio\" is not among the shop's 2 manufacturer entries (vendor_manufacturer): the entry is created with the product." ]
      )
      expect(plan.creates).to eq([ { "type" => "vendor_manufacturer", "name" => "Cloudlslet Studio", "metafield" => "manufacturer" } ])
      expect(metafield(plan, "manufacturer")).to eq(
        "namespace" => "hsmc_meta", "key" => "manufacturer", "type" => "metaobject_reference", "value" => nil,
        "shows" => "Cloudlslet Studio (entry to be created)", "pending" => "vendor_manufacturer"
      )
      expect(plan.product["vendor"]).to eq("Cloudlslet Studio")
    end

    it "is a shop that was never read" do
      prepared = prepare(supplier_listing(**attributes)).prepared
      plan = plan_for(prepared)

      expect(codes_of(plan.blockers)).to include("references_missing")
      expect(plan.metafields).to eq([])
    end

    it "is a reading that is older than a day" do
      prepared = prepared_product

      expect(codes_of(plan_for(prepared, now: 23.hours.from_now).blockers)).to eq([])
      expect(codes_of(plan_for(prepared, now: 25.hours.from_now).blockers)).to eq(%w[references_outdated])
    end

    it "is a shop with several locations: the stock is not put somewhere" do
      two = { "ReferenceLocations" => shopify_ok({ "locations" => { "nodes" => [
        { "id" => "gid://shopify/Location/11", "name" => "A", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false },
        { "id" => "gid://shopify/Location/12", "name" => "B", "isActive" => true, "fulfillsOnlineOrders" => true, "isFulfillmentService" => false }
      ] } }) }
      plan = plan_for(prepared_product(shop: two))

      expect(codes_of(plan.blockers)).to eq(%w[stock_location_unclear])
      expect(plan.stock_location).to be_nil
    end

    it "is not a missing image the review excluded: only approved images are handed on" do
      prepared = prepared_product
      Imports::Decisions.new(prepared, by: "owner@example.com").decide_image(prepared.images.first, "excluded")
      plan = plan_for(prepared.reload)

      expect(plan.media.size).to eq(1)
      expect(plan.media.map { |image| image["url"] }).not_to include(prepared.images.first.product_image.original_url)
    end
  end

  # The stock rule (owner, 2026-12-08) gives the starting stock of a new
  # product: up to 2, fewer where the supplier states fewer, none where it
  # is not known what the supplier has.
  describe "the starting stock" do
    def quantities(plan) = plan.variants.map { |variant| variant["quantity"] }

    it "is no more than the supplier states" do
      prepared = prepared_product(availability: "in_stock", stock_quantity: 1)
      expect(quantities(plan_for(prepared))).to eq([ 1 ])
    end

    it "is 0 for a variant the supplier sold out, with a note" do
      prepared = prepared_product
      prepared.supplier_product.update_columns(availability: "out_of_stock")
      plan = plan_for(prepared)

      expect(quantities(plan)).to eq([ 0 ])
      expect(plan.notes.map(&:code)).to include("starting_stock_zero")
      expect(plan).not_to be_blocked
    end

    it "is none, and the product is not created, where it is not known what the supplier has" do
      prepared = prepared_product
      prepared.supplier_product.update_columns(last_scraped_at: 4.days.ago)
      plan = plan_for(prepared)

      expect(quantities(plan)).to eq([ nil ])
      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to include(
        [ "stock_undecided", "Variant \"Regular / 1:6\" gets no starting stock: The listing was last read on #{prepared.supplier_product.last_scraped_at.utc.iso8601}. A push reads it again before it creates the product." ]
      )
    end

    # The plan reads the database alone: what a push found reading the
    # listing just now is told to it (Shopify::ListingReading).
    it "says what became of the listing a push read again just now" do
      prepared = prepared_product
      listing = prepared.supplier_product
      listing.update_columns(last_scraped_at: 4.days.ago)
      plan = plan_for(prepared.reload, readings: { listing.id => "It could not be read again just now." })

      expect(plan.blockers.map(&:detail)).to include("Variant \"Regular / 1:6\" gets no starting stock: The listing was last read on #{listing.last_scraped_at.utc.iso8601}. It could not be read again just now.")
    end

    it "names the listing's button where a push does not read it again" do
      prepared = prepared_product
      prepared.supplier_product.update_columns(last_error: { "class" => "Http::StatusError", "message" => "boom" })

      expect(plan_for(prepared).blockers.map(&:detail)).to include(
        "Variant \"Regular / 1:6\" gets no starting stock: The last reading of the listing failed. \"Re-fetch details\" on the listing's page (tab \"Supplier data\") reads it again."
      )
    end

    it "is not the plan's business for a product the shop has: that one keeps its stock" do
      prepared = prepared_product
      prepared.create_shop_product!(shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, origin: "existing", basis: "title", linked_by: "owner@example.com")
      prepared.supplier_product.update_columns(last_scraped_at: 4.days.ago)
      plan = plan_for(prepared.reload)

      expect(quantities(plan)).to eq([ nil ])
      expect(codes_of(plan.problems)).not_to include("stock_undecided")
    end
  end

  describe "what the shop leaves out" do
    it "is a metafield it does not define, with a note" do
      without = { "ReferenceMetafieldDefinitions" => shopify_ok({ "metafieldDefinitions" => ShopifyHelpers.page(ShopifyHelpers::REFERENCE_DEFINITIONS.reject { |definition| definition["key"] == "edition_size" }) }) }
      plan = plan_for(prepared_product(shop: without))

      expect(plan).not_to be_blocked
      expect(metafield(plan, "edition_size")).to be_nil
      expect(plan.notes.map(&:detail)).to include("The shop defines no metafield hsmc_meta.edition_size: it is left out.")
    end

    it "is a metafield of another type than the import writes" do
      changed = ShopifyHelpers::REFERENCE_DEFINITIONS.map { |definition| definition["key"] == "release_date" ? definition.merge("type" => { "name" => "single_line_text_field" }) : definition }
      plan = plan_for(prepared_product(shop: { "ReferenceMetafieldDefinitions" => shopify_ok({ "metafieldDefinitions" => ShopifyHelpers.page(changed) }) }))

      expect(metafield(plan, "release_date")).to be_nil
      expect(codes_of(plan.notes)).to include("metafield_type")
    end

    it "is a language the product has no text in" do
      prepared = prepared_product
      prepared.update_columns(translations: prepared.translations.except("fr"))
      plan = plan_for(prepared)

      expect(plan.translations.map { |translation| translation["locale"] }).to eq(%w[de])
      expect(plan.notes.map(&:detail)).to include("The shop publishes \"fr\", and the product has no text in it.")
    end

    it "is the instalment plan for goods that are in stock" do
      plan = plan_for(prepared_product(availability: "in_stock"))

      expect(plan.selling_plan).to be_nil
      expect(metafield(plan, "warehouse_location")).to include("value" => "gid://shopify/Metaobject/602", "shows" => "Released in China")
      expect(codes_of(plan.notes)).to eq([])
    end
  end

  describe "product type and category" do
    def products_of(franchise, *categories)
      nodes = categories.map { |category| { "franchise" => { "value" => "gid://shopify/Metaobject/#{franchise}" }, "category" => { "value" => category } } }
      { "ReferenceProductConventions" => shopify_ok({ "products" => ShopifyHelpers.page(nodes) }) }
    end

    def note_of(plan) = plan.notes.detect { |problem| problem.code == "product_type_open" }&.detail

    it "follow the category the shop's other products of the franchise carry: a statue of a game character is a figurine" do
      plan = plan_for(prepared_product)

      expect(plan.product["productType"]).to eq("Collectibles > Video Games > Figurines")
      expect(metafield(plan, "category")["value"]).to eq("Computer Games")
      expect(plan_for(prepared_product(shop: products_of(101, "Anime and Manga"))).product["productType"]).to eq("Collectibles > Comics > Figurines")
    end

    it "stay empty when the shop's products of the franchise do not agree, or when it has none" do
      split = plan_for(prepared_product(shop: products_of(101, "Anime and Manga", "Computer Games")))
      none = plan_for(prepared_product(shop: products_of(102, "Anime and Manga")))

      expect(split.product["productType"]).to be_nil
      expect(metafield(split, "category")).to be_nil
      expect(note_of(split)).to eq("Product type and category stay empty: the shop's products of \"Elden Ring\" do not agree on a category.")
      expect(note_of(none)).to eq("Product type and category stay empty: the shop has no product of \"Elden Ring\" with a category.")
      expect(split).not_to be_blocked
    end

    it "keep the category and leave the type open where there is no rule for the category" do
      plan = plan_for(prepared_product(shop: products_of(101, "Board Games")))

      expect(plan.product["productType"]).to be_nil
      expect(note_of(plan)).to eq("Product type stays empty: there is no rule for the category \"Board Games\".")
      expect(plan.notes.map(&:detail)).to include("\"Board Games\" is not among the choices of hsmc_meta.category: it is left out.")
    end

    # #115: the category a person chose for the franchise on the page
    # "Franchises" stands where the shop's own products do not say.
    describe "with a category a person chose for the franchise" do
      def file_under(category) = Franchise.find_by!(name: "Elden Ring").update!(category: category, category_set_by: "anna@example.com", category_set_at: Time.current)

      it "gives category and product type where the shop has no product of the franchise with one, and where its products do not agree" do
        [ products_of(102, "Computer Games"), products_of(101, "Anime and Manga", "Computer Games") ].each do |shop|
          prepared = prepared_product(shop: shop)
          before = plan_for(prepared)
          file_under("Anime and Manga")
          plan = plan_for(prepared.reload)

          expect(plan.product["productType"]).to eq("Collectibles > Comics > Figurines")
          expect(metafield(plan, "category")).to include("value" => "Anime and Manga", "type" => "single_line_text_field")
          expect(note_of(plan)).to be_nil
          # Another plan: a dry run made before the choice is no basis for a write.
          expect(plan.digest).not_to eq(before.digest)
          Franchise.find_by!(name: "Elden Ring").update!(category: nil)
        end
      end

      it "gives way to the category more than half of the shop's products of the franchise carry" do
        prepared = prepared_product
        before = plan_for(prepared)
        file_under("Anime and Manga")
        plan = plan_for(prepared.reload)

        expect(metafield(plan, "category")["value"]).to eq("Computer Games")
        expect(plan.product["productType"]).to eq("Collectibles > Video Games > Figurines")
        expect(plan.digest).to eq(before.digest)
      end

      it "is left out where it is not among the choices of the shop's metafield, and leaves the type open where there is no rule for it" do
        prepared = prepared_product(shop: products_of(102, "Computer Games"))
        file_under("Board Games")
        plan = plan_for(prepared.reload)

        expect(plan.product["productType"]).to be_nil
        expect(metafield(plan, "category")).to be_nil
        expect(note_of(plan)).to eq("Product type stays empty: there is no rule for the category \"Board Games\".")
        expect(plan.notes.map(&:detail)).to include("\"Board Games\" is not among the choices of hsmc_meta.category: it is left out.")
      end

      it "names the type of a franchise the shop has no entry for, which still blocks the plan" do
        prepared = prepared_product
        Franchise.find_by!(name: "Elden Ring").update!(name: "Sekiro", shopify_metaobject_id: nil)
        FranchiseAlias.delete_all
        open = plan_for(prepared.reload)
        expect(note_of(open)).to eq("Product type and category stay empty: the franchise is not in the shop.")

        Franchise.find_by!(name: "Sekiro").update!(category: "Computer Games")
        plan = plan_for(prepared.reload)

        expect(codes_of(plan.blockers)).to eq(%w[franchise_not_in_shop])
        expect(plan.product["productType"]).to eq("Collectibles > Video Games > Figurines")
        expect(note_of(plan)).to be_nil
      end
    end

    # Owner, 2026-12-11 (#26, question 1).
    it "make a figurine of a franchise the shop files under \"Books & Films\" or \"Other\"" do
      [ "Books & Films", "Other" ].each do |category|
        plan = plan_for(prepared_product(shop: products_of(101, category)))

        expect(plan.product["productType"]).to eq("Collectibles > Figurines")
        expect(note_of(plan)).to be_nil
      end
    end
  end

  # Owner, 2026-12-11 (#26, question 1; #58): every product the import
  # creates gets Shopify's standard category, read with the references.
  describe "Shopify's standard category" do
    let(:full_name) { "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" }

    def searched(*nodes) = { "ReferenceStandardCategory" => shopify_ok({ "taxonomy" => { "categories" => ShopifyHelpers.page(nodes) } }) }
    def blocker_of(plan, code) = plan.blockers.detect { |problem| problem.code == code }&.detail
    def link(prepared, origin, id: ShopifyHelpers::SHOP_PRODUCT_ID)
      prepared.create_shop_product!(shopify_product_id: id, origin: origin, basis: ("title" if origin == "existing"), linked_by: "owner@example.com")
      prepared.reload
    end

    it "is the category's ID and full name as the references found them, for a new product" do
      plan = plan_for(prepared_product)

      expect(plan.product["category"]).to eq("id" => "gid://shopify/TaxonomyCategory/ae-2-2", "fullName" => full_name)
      expect(plan).not_to be_blocked
    end

    it "does not depend on the franchise or the category the shop files it under" do
      plan = plan_for(prepared_product(shop: { "ReferenceProductConventions" => shopify_ok({ "products" => ShopifyHelpers.page([]) }) }))

      expect(plan.product).to include("productType" => nil, "category" => { "id" => "gid://shopify/TaxonomyCategory/ae-2-2", "fullName" => full_name })
      expect(codes_of(plan.notes)).to include("product_type_open")
      expect(metafield(plan, "category")).to be_nil
    end

    it "stops a new product where the taxonomy has no category with exactly the full name, and the sentence names it" do
      prepared = prepared_product(shop: searched(ShopifyHelpers.taxonomy_category("ae-2-2-1", "#{full_name} > Autographs")))
      plan = plan_for(prepared)
      read_at = ShopReference.minimum(:read_at).utc.iso8601

      expect(plan.product["category"]).to be_nil
      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [
        "product_category_missing",
        "Shopify's taxonomy has no category with the full name \"#{full_name}\" (the references read at #{read_at}, searched for \"Collectibles\"): " \
        "a new product is created with this category or not at all. Where Shopify renamed it, the owner names the new full name (Shopify::ProductPlan::STANDARD_CATEGORY)."
      ] ])
    end

    it "stops a new product where several categories have the full name" do
      plan = plan_for(prepared_product(shop: searched(ShopifyHelpers::STANDARD_CATEGORY, ShopifyHelpers.taxonomy_category("ae-9-9", full_name))))

      expect(blocker_of(plan, "product_category_missing")).to start_with("Shopify's taxonomy has 2 categories with the full name \"#{full_name}\"")
        .and end_with("which one is meant is not guessed, and a new product is created with this category or not at all.")
    end

    it "is not looked for in references read before the search existed: those are outdated, and a push reads them again" do
      prepared = prepared_product
      ShopReference.where(kind: "taxonomy_category").delete_all
      plan = plan_for(prepared)

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [
        "references_outdated",
        "The shop's references were read at #{ShopReference.minimum(:read_at).utc.iso8601}, before a reading looked for Shopify's standard category: " \
        "a push reads them again before it builds its plan."
      ] ])
      expect(Shopify::ReferenceReading.due?(now: Time.current)).to be(true)
    end

    it "is none for a product the shop had before, which is not stopped where the taxonomy has no such category" do
      prepared = link(prepared_product(shop: searched), "existing")
      plan = plan_for(prepared)

      expect(plan.product).to include("category" => nil)
      expect(codes_of(plan.problems)).not_to include("product_category_missing")
      expect(plan).not_to be_blocked
    end

    it "is what a product the import created is compared with, and none where the taxonomy has no such category" do
      expect(plan_for(link(prepared_product, "created")).product["category"]).to eq("id" => "gid://shopify/TaxonomyCategory/ae-2-2", "fullName" => full_name)

      plan = plan_for(link(prepared_product(shop: searched), "created", id: "gid://shopify/Product/7002"))
      expect(plan.product["category"]).to be_nil
      expect(codes_of(plan.problems)).not_to include("product_category_missing")
    end
  end

  describe "what the shop already has" do
    let(:prepared) { prepared_product }

    def existing(overrides) = Shopify::ExistingProducts.new(client: (stub_shop_references(overrides) && shopify_client))

    it "is asked only when a reader is given, with queries" do
      plan = plan_for(prepared, existing: existing({}))

      expect(plan).not_to be_blocked
      expect(shopify_operations).to eq(%w[ExistingVariants ShopCatalogue])
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "stops a product whose SKU is taken, also by a draft" do
      taken = { "ExistingVariants" => shopify_ok({ "productVariants" => page([
        { "id" => "gid://shopify/ProductVariant/1", "sku" => "Dragon-Studio-Messmer", "product" => { "id" => "gid://shopify/Product/7", "title" => "Old Messmer", "status" => "DRAFT" } },
        { "id" => "gid://shopify/ProductVariant/2", "sku" => "dragon-studio-messmer-2", "product" => { "id" => "gid://shopify/Product/8", "title" => "Another", "status" => "ACTIVE" } }
      ]) }) }
      plan = plan_for(prepared, existing: existing(taken))

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([
        [ "sku_in_shop", "The shop already has the SKU Dragon-Studio-Messmer: \"Old Messmer\" (draft, gid://shopify/Product/7)." ]
      ])
    end

    it "stops a product the shop has under the same title or from the same studio with the same character" do
      found = { "ShopCatalogue" => shopify_ok(shop_catalogue([
        catalogue_product(7, "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio"),
        catalogue_product(9, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio"),
        catalogue_product(10, "Elden Ring - Malenia | 1:6 Resin Statue | by Dragon Studio")
      ])) }
      plan = plan_for(prepared, existing: existing(found))

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail[/gid\S+\d/] ] }).to eq([
        [ "title_in_shop", "gid://shopify/Product/7" ], [ "similar_in_shop", "gid://shopify/Product/9" ]
      ])
      expect(plan.blockers.last.detail).to eq(
        "The shop has a product of this studio that names the character: \"Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio\" (active, gid://shopify/Product/9). " \
        "Agreed: the studio \"Dragon Studio\" (the shop's vendor); every word of the character \"Messmer\" is in the shop's title (\"messmer\")."
      )
      expect(shopify_requests.map { |body| body["variables"] }).to eq([ { "query" => "sku:\"dragon-studio-messmer\"" }, { "after" => nil } ])
      expect(plan.matches.map { |match| match.values_at("product_id", "basis", "bases") }).to eq([
        [ "gid://shopify/Product/7", "title", %w[title similar] ], [ "gid://shopify/Product/9", "similar", %w[similar] ]
      ])
    end

    it "is not known when the shop was not asked" do
      expect(plan_for(prepared).matches).to be_nil
    end
  end

  # #104: the shop's product under a shorter or differently written name.
  describe "a product of the shop whose name agrees only by the wider rule" do
    let(:prepared) { prepared_product }
    let(:by) { "owner@example.com" }

    def existing(*products) = Shopify::ExistingProducts.new(client: (stub_shop_references("ShopCatalogue" => shopify_ok(shop_catalogue(products))) && shopify_client))
    def found(plan) = plan.problems.select { |problem| problem.detail.include?("Agreed: ") }.map { |problem| [ problem.code, problem.blocks, problem.detail ] }

    # The prepared product as another statue: its names, and its listing's.
    def named(studio, character, title, listing: character)
      prepared.supplier_product.update_columns(studio: studio, character: listing)
      prepared.update_columns(studio: studio, character: character, title: title)
      prepared.reload
    end

    it "stops prepared product 652: the model's long name has every word of the shop's" do
      named("Aries Force Studio", "Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant", "Resident Evil - Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant | by Aries Force Studio")
      plan = plan_for(prepared, existing: existing(
        catalogue_product(7, "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by Aries Force Studio"),
        catalogue_product(8, "Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by HP Studio")
      ))

      expect(plan).to be_blocked
      expect(found(plan)).to eq([ [
        "similar_in_shop", true,
        "The shop has a product of this studio that may be this statue: \"Resident Evil Requiem - Leon & Grace | 1:4 Resin Statue | by Aries Force Studio\" " \
        "(active, gid://shopify/Product/7). Agreed: the studio \"Aries Force Studio\" (the shop's vendor); every word of the shop's name is in the character " \
        "\"Leon S. Kennedy & Grace Ashcroft & T-501 Tyrant\" (\"leon\", \"grace\")."
      ] ])
      expect(plan.matches.sole).to include("basis" => "similar", "agreed" => a_hash_including("how" => "contained", "whole" => false))
    end

    it "is found by the name the supplier gives, where the prepared character is another" do
      named("Dream Studio", "Monkey D. Luffy", "One Piece - Monkey D. Luffy | by Dream Studio", listing: "Gear 4 Tankman Luffy")
      plan = plan_for(prepared, existing: existing(catalogue_product(7, "One Piece - Gear 4 Tankman | by Dream Studio")))

      expect(found(plan).sole).to match([ "similar_in_shop", true, a_string_ending_with("the supplier's name \"Gear 4 Tankman Luffy\" (\"gear\", \"tankman\").") ])
    end

    # The owner, 2026-12-22: the shop's draft 10621512515913 and its active
    # product 10220666159433 are the same article.
    describe "the shop's two Yor Forgers" do
      let(:draft) { catalogue_product(10_621_512_515_913, "Spy x Family - Yor Forger | 1:4 Resin Statue | by AstralSpirit Studio", status: "DRAFT") }
      let(:active) { catalogue_product(10_220_666_159_433, "Spy x Family - Yor | 1:4 Resin Statue | by AstralSpirit Studio") }

      it "stops ours as \"Yor Forger\" beside the shop's \"Yor\"" do
        plan = plan_for(named("AstralSpirit Studio", "Yor Forger", draft["title"]), existing: existing(active))

        expect(found(plan).sole).to match([ "similar_in_shop", true, a_string_including("may be this statue: \"#{active['title']}\" (active, #{active['id']})", "(\"yor\").") ])
      end

      it "stops ours as \"Yor\" beside the shop's \"Yor Forger\", as before" do
        plan = plan_for(named("AstralSpirit Studio", "Yor", active["title"]), existing: existing(draft))

        expect(found(plan).sole).to match([ "similar_in_shop", true, a_string_including("that names the character: \"#{draft['title']}\" (draft, #{draft['id']})") ])
      end

      it "notes the active one where ours is linked to the draft, and stops nothing" do
        named("AstralSpirit Studio", "Yor Forger", draft["title"])
        Imports::Decisions.new(prepared, by: by).link_shop_product(draft["id"], title: draft["title"], basis: "title")
        plan = plan_for(prepared.reload, existing: existing(draft, active))

        expect(plan).not_to be_blocked
        expect(found(plan)).to eq([ [
          "similar_beside_link", false,
          "The shop has another product of this studio that may be this statue: \"#{active['title']}\" (active, #{active['id']}). " \
          "Agreed: the studio \"AstralSpirit Studio\" (the shop's vendor); every word of the shop's name is in the character \"Yor Forger\" (\"yor\"). " \
          "This product keeps its link; say whether that one is another statue."
        ] ])
        expect(plan.matches.map { |match| match["product_id"] }).to contain_exactly(draft["id"], active["id"])
      end

      it "is settled by a person's word that the active one is another statue" do
        named("AstralSpirit Studio", "Yor Forger", draft["title"])
        Imports::Decisions.new(prepared, by: by).declare_other_statue(active["id"], title: active["title"], basis: "similar")

        fresh = plan_for(prepared.reload, existing: existing(active))
        expect(fresh).not_to be_blocked
        expect(codes_of(fresh.notes)).to include("other_statue_in_shop")

        Imports::Decisions.new(prepared, by: by).link_shop_product(draft["id"], title: draft["title"], basis: "title")
        linked = plan_for(prepared.reload, existing: existing(draft, active))
        expect(linked).not_to be_blocked
        expect(codes_of(linked.notes)).to include("other_statue_in_shop")
        expect(codes_of(linked.notes)).not_to include("similar_beside_link")
      end
    end

    describe "beside a link" do
      def linked(studio, character, listing: character)
        named(studio, character, "One Piece - #{character} | by #{studio}", listing: listing)
        Imports::Decisions.new(prepared, by: by).link_shop_product("6", title: "Ours", basis: "manual")
        prepared.reload
      end

      it "is a note where the listing's name agrees and the prepared character does not" do
        plan = plan_for(linked("Dream Studio", "Monkey D. Luffy", listing: "Gear 4"),
                        existing: existing(catalogue_product(7, "One Piece - Gear 4 Snakeman | 1:4 Resin Statue | by Dream Studio")))

        expect(plan).not_to be_blocked
        expect(found(plan).sole).to match([ "similar_beside_link", false, a_string_including("every word of the supplier's name \"Gear 4\" is in the shop's title (\"gear\").") ])
      end

      # What stopped it before #104 still does: that rule compared the vendor
      # with the shop's entry, not with the studio as the import writes it.
      it "is a blocker where the shop's spelling of the studio is the vendor" do
        ours = linked("Hao Bo Studio", "Chun Li")
        type = ShopReference.find_by!(kind: "entry", name: "Dragon Studio").reference_type
        Shopify::References.add_entry(type: type, shop_id: "gid://shopify/Metaobject/209", handle: "hao-bo-studio", name: "HaoBo Studio")

        plan = plan_for(ours, existing: existing(catalogue_product(7, "Street Fighter - Chun Li | 1:4 Resin Statue | by HaoBo Studio")))

        expect(plan.product["vendor"]).to eq("HaoBo Studio")
        expect(plan.blockers.map(&:code)).to include("similar_in_shop")
        expect(codes_of(plan.notes)).not_to include("similar_beside_link")
      end
    end

    it "is nothing where it is the linked product itself" do
      named("AstralSpirit Studio", "Yor Forger", "Spy x Family - Yor Forger | by AstralSpirit Studio")
      Imports::Decisions.new(prepared, by: by).link_shop_product("7", title: "Yor", basis: "manual")
      plan = plan_for(prepared.reload, existing: existing(catalogue_product(7, "Spy x Family - Yor | by AstralSpirit Studio")))

      expect(plan).not_to be_blocked
      expect(found(plan)).to eq([])
    end
  end

  describe "the digest" do
    let(:prepared) { prepared_product }

    it "covers what would be written: not when the plan was built, and not whether the shop was asked" do
      digest = plan_for(prepared).digest
      existing = Shopify::ExistingProducts.new(client: (stub_shop_references && shopify_client))

      expect(plan_for(prepared, now: 1.hour.from_now).digest).to eq(digest)
      expect(plan_for(prepared, existing: existing).digest).to eq(digest)
    end

    it "changes with a value that would be written" do
      digest = plan_for(prepared).digest
      prepared.variants.first.update_columns(price_eur: prepared.variants.first.price_eur + 5)

      expect(plan_for(prepared.reload).digest).not_to eq(digest)
    end

    # A dry run of a new product made before #58 named no category: a write
    # that confirms it is refused (preview_outdated), and the shop is read again.
    it "covers the ID of the standard category, and not the time it was read at" do
      digest = plan_for(prepared).digest
      travel_to(2.hours.from_now) { read_shop_references }
      expect(ShopReference.find_by(kind: "taxonomy_category").read_at).to be > 1.hour.from_now
      expect(plan_for(prepared, now: 2.hours.from_now).digest).to eq(digest)

      ShopReference.where(kind: "taxonomy_category").update_all(shop_id: "gid://shopify/TaxonomyCategory/ae-2-9")
      expect(plan_for(prepared, now: 2.hours.from_now).digest).not_to eq(digest)
    end
  end

  describe "a product that is linked to one of the shop" do
    let(:prepared) { prepared_product }
    let(:linked) { catalogue_product(ShopifyHelpers::SHOP_PRODUCT_ID[/\d+\z/], "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio") }
    let(:second) { catalogue_product(9, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", status: "DRAFT") }
    let(:found) { shop_with(linked, second) }

    def shop_with(*products) = { "ShopCatalogue" => shopify_ok(shop_catalogue(products)) }

    def existing(overrides) = Shopify::ExistingProducts.new(client: (stub_shop_references(overrides) && shopify_client))

    it "is to be created while there is no link" do
      expect(plan_for(prepared)).to have_attributes(target: nil, action: "create")
    end

    it "is to be completed, and the linked product does not stand in the way" do
      Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, title: "Messmer in the shop", basis: "title")
      plan = plan_for(prepared.reload, existing: existing(shop_with(linked)))

      expect(plan).to have_attributes(action: "complete", target: { "id" => ShopifyHelpers::SHOP_PRODUCT_ID, "origin" => "existing", "basis" => "title", "title" => "Messmer in the shop" })
      expect(plan).not_to be_blocked
      expect(plan.product).to include("title" => "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
    end

    it "is stopped by another product of the shop that looks like it: the link may point at the wrong one" do
      Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID)
      plan = plan_for(prepared.reload, existing: existing(found))

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail[/gid\S+\d/] ] }).to eq([ [ "similar_in_shop", "gid://shopify/Product/9" ] ])
    end

    it "is not stopped by another product of the shop a person said is another statue" do
      decisions = Imports::Decisions.new(prepared, by: "owner@example.com")
      decisions.link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID)
      decisions.declare_other_statue("gid://shopify/Product/9", basis: "similar")
      plan = plan_for(prepared.reload, existing: existing(found))

      expect(plan).not_to be_blocked
      expect(codes_of(plan.notes)).to include("other_statue_in_shop")
    end
  end

  # The owner, 2026-12-09: only a person's word that a product of the shop is
  # another statue lifts what that product's being found stands in the way of.
  describe "a product of the shop a person said is another statue" do
    let(:prepared) { prepared_product }
    let(:title) { "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" }
    let(:similar) { catalogue_product(9, "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio") }

    def existing(overrides) = Shopify::ExistingProducts.new(client: (stub_shop_references(overrides) && shopify_client))
    def declare(id, **options) = Imports::Decisions.new(prepared, by: "owner@example.com").declare_other_statue(id, **options)

    def shop(titled: [], of_studio: [], variants: [])
      existing(
        "ExistingVariants" => shopify_ok({ "productVariants" => page(variants) }),
        "ShopCatalogue" => shopify_ok(shop_catalogue((titled + of_studio).uniq))
      )
    end

    it "no longer stands in the way and is a note, while every other product of the shop still does" do
      titled = catalogue_product(7, title, status: "DRAFT")
      declare("9", title: similar["title"], basis: "similar")

      plan = plan_for(prepared.reload, existing: shop(titled: [ titled ], of_studio: [ titled, similar ]))

      expect(plan.blockers.map { |problem| [ problem.code, problem.detail[/gid\S+\d/] ] }).to eq([ [ "title_in_shop", "gid://shopify/Product/7" ] ])
      expect(plan.notes.select { |problem| problem.code == "other_statue_in_shop" }.map(&:detail)).to eq([
        "The shop has \"#{similar['title']}\" (active, gid://shopify/Product/9), found by similar: owner@example.com said it is another statue."
      ])
    end

    it "no longer stands in the way when another prepared product is linked to it" do
      prepared
      other = prepare(supplier_listing(**attributes, external_id: "malenia", original_title: "Elden Ring Malenia Statue", character: "Malenia")).prepared
      Imports::Decisions.new(other, by: "owner@example.com").link_shop_product("9")
      declare("9", basis: "similar")

      plan = plan_for(prepared.reload, existing: shop(of_studio: [ similar ]))

      expect(plan).not_to be_blocked
      expect(codes_of(plan.notes)).to include("other_statue_in_shop")
    end

    it "stands in the way while the product has its SKU: it is prepared again first" do
      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "Dragon-Studio-Messmer", "product" => { "id" => "gid://shopify/Product/7", "title" => "Old Messmer", "status" => "DRAFT" } }
      declare("7", title: "Old Messmer", basis: "sku", skus: %w[Dragon-Studio-Messmer])

      plan = plan_for(prepared.reload, existing: shop(variants: [ variant ]))
      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [
        "sku_of_other_statue",
        "\"Old Messmer\" (draft, gid://shopify/Product/7) has the SKU Dragon-Studio-Messmer, and owner@example.com said it is another statue: " \
        "this product needs a SKU of its own. It gets one when it is prepared again; a SKU a person set is changed by a person."
      ] ])

      prepare(prepared)
      plan = plan_for(prepared.reload, existing: shop(variants: [ variant ]))
      expect(plan.skus).to eq(%w[dragon-studio-messmer-2.0])
      expect(plan).not_to be_blocked
    end

    # The owner, 2026-12-09: the second statue is the "2.0", in the SKU and
    # in the title. Until the product was prepared again, the title of the
    # other statue stands in the way as its SKU does.
    it "stands in the way while the product has its title: it is prepared again first, and is the 2.0" do
      prepared
      titled = catalogue_product(7, title)
      in_shop = -> { shop(titled: [ titled ], of_studio: [ titled ]) }
      declare("7", title: title, basis: "title")

      plan = plan_for(prepared.reload, existing: in_shop.call)
      expect(plan.blockers.map { |problem| [ problem.code, problem.detail ] }).to eq([ [
        "title_of_other_statue",
        "\"#{title}\" (active, gid://shopify/Product/7) has this title, and owner@example.com said it is another statue: " \
        "this product needs a title of its own. It gets a number when it is prepared again; a title a person set is changed by a person."
      ] ])

      prepare(prepared)
      plan = plan_for(prepared.reload, existing: in_shop.call)

      expect(plan).not_to be_blocked
      expect(plan).to have_attributes(action: "create", skus: %w[dragon-studio-messmer-2.0])
      expect(plan.product["title"]).to eq("Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
      expect(plan.notes.select { |problem| problem.code == "other_statue_in_shop" }.map(&:detail)).to eq([
        "The shop has \"#{title}\" (active, gid://shopify/Product/7), found by similar: owner@example.com said it is another statue."
      ])
    end

    it "is created beside a product with its title and its SKU, once it was prepared again: the second statue is the 2.0" do
      prepared
      first = catalogue_product(7, title)
      variant = { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer", "product" => first }
      in_shop = -> { shop(variants: [ variant ], titled: [ first ]) }
      expect(codes_of(plan_for(prepared, existing: in_shop.call).blockers)).to eq(%w[sku_in_shop])

      declare("7", title: title, basis: "sku", skus: %w[dragon-studio-messmer])
      expect(codes_of(plan_for(prepared.reload, existing: in_shop.call).blockers)).to eq(%w[sku_of_other_statue title_of_other_statue])

      prepare(prepared)
      plan = plan_for(prepared.reload, existing: in_shop.call)

      expect(plan).not_to be_blocked
      expect(plan).to have_attributes(action: "create", skus: %w[dragon-studio-messmer-2.0])
      expect(plan.product["title"]).to eq("Elden Ring - Messmer 2.0 | 1:6 Resin Statue | by Dragon Studio")
    end
  end
end
