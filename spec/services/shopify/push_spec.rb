require "rails_helper"

# Bringing a prepared product into the shop: a dry run by default, and a
# write that creates once, completes afterwards and reads back what it did.
RSpec.describe Shopify::Push do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:by) { "owner@example.com" }
  let(:title) { "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" }
  let(:sku) { "dragon-studio-messmer" }
  let(:group) { { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } }
  let(:seal_base) { "https://app.sealsubscriptions.com/shopify/merchant/api" }
  let(:no_seal) { Seal::Client.new(token: nil) }
  let(:reader) { shopify_client }
  let(:writer) { shopify_client(allow_mutations: true) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A prepared product and the shop it is pushed to, with the shop's
  # references read into the database.
  def prepared_for(shop_options = {}, **changes)
    prepared = prepare(supplier_listing(**attributes, **changes)).prepared
    @shop = WritableShop.new(self, **shop_options)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    prepared.reload
  end

  attr_reader :shop

  def dry_run(prepared, seal: no_seal) = described_class.new(by: by, client: reader, seal: seal).call(prepared)
  def write(prepared, seal: no_seal) = described_class.new(by: by, client: writer, seal: seal, write: true).call(prepared)
  def steps(push) = push.steps.map { |entry| [ entry["name"], entry["status"] ] }
  def step(push, name) = push.steps.detect { |entry| entry["name"] == name }
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def sent_operations = shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq

  describe "a dry run" do
    it "is what a push is unless it is told otherwise: it sends queries only and records what would be sent" do
      prepared = prepared_for
      push = dry_run(prepared)

      expect(push).to have_attributes(status: "planned", dry_run: true, action: "create", started_by: by, shopify_product_id: nil)
      expect(steps(push)).to eq([ %w[create_product planned], %w[images planned], %w[translations planned], %w[sales_channels planned], %w[selling_plan skipped] ])
      expect(sent_operations).to eq(%w[query])
      expect(shop.mutations).to be_empty
      expect(ShopProduct.count).to eq(0)
    end

    it "shows the draft exactly as it would be sent: decimals as text, a starting stock of two at the shop's location" do
      prepared = prepared_for
      input = step(dry_run(prepared), "create_product").dig("variables", "input")
      variant = prepared.variants.first

      expect(step(dry_run(prepared), "create_product")["operation"]).to eq("CreateProduct")
      expect(input).to include(
        "title" => title, "vendor" => "Dragon Studio", "productType" => "Collectibles > Video Games > Figurines", "tags" => [ "SMM" ],
        "templateSuffix" => "free-shipping-product", "status" => "DRAFT", "productOptions" => [ { "name" => "Title", "values" => [ { "name" => "Default Title" } ] } ]
      )
      expect(input["variants"]).to eq([ {
        "optionValues" => [ { "optionName" => "Title", "name" => "Default Title" } ], "sku" => sku, "price" => "#{variant.price_eur.to_i}.00", "inventoryPolicy" => "DENY",
        "inventoryItem" => { "tracked" => true, "cost" => format("%.2f", variant.cost_per_item_eur.round(2)) },
        "inventoryQuantities" => [ { "locationId" => "gid://shopify/Location/11", "name" => "available", "quantity" => 2 } ]
      } ])
      expect(input["metafields"]).to include(
        { "namespace" => "hsmc_meta", "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" },
        { "namespace" => "hsmc_meta", "key" => "scale", "type" => "list.metaobject_reference", "value" => "[\"gid://shopify/Metaobject/301\"]" },
        { "namespace" => "hsmc_meta", "key" => "edition_size", "type" => "single_line_text_field", "value" => "199" }
      )
    end

    # Owner, 2026-12-11 (#58).
    it "shows Shopify's standard category in the draft, by the ID the references read" do
      prepared = prepared_for
      push = dry_run(prepared)

      expect(step(push, "create_product").dig("variables", "input", "category")).to eq("gid://shopify/TaxonomyCategory/ae-2-2")
      expect(step(push, "create_product")["about"]).to eq("category" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles")
      expect(push.status).to eq("planned")
    end

    it "shows what follows the draft: the approved images, every language, every sales channel" do
      prepared = prepared_for
      push = dry_run(prepared)

      expect(step(push, "images")["variables"]).to include("product" => { "id" => "(the new product)" })
      expect(step(push, "images").dig("variables", "media").size).to eq(prepared.approved_images.size)
      expect(step(push, "images").dig("variables", "media").first).to include("alt" => title, "mediaContentType" => "IMAGE")
      expect(step(push, "translations").dig("variables", "translations").map { |translation| translation.values_at("locale", "key") }).to eq([ %w[de title], %w[de body_html], %w[fr title], %w[fr body_html] ])
      expect(step(push, "translations").dig("variables", "translations").first).to include("value" => "Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio", "translatableContentDigest" => "(read before the write)")
      expect(step(push, "sales_channels").dig("variables", "input")).to eq([ { "publicationId" => "gid://shopify/Publication/21" }, { "publicationId" => "gid://shopify/Publication/22" } ])
    end

    it "says that the app could not write, and is not stopped by it" do
      prepared = prepared_for({ scopes: Shopify::Scopes::INSPECTION })
      push = dry_run(prepared)

      expect(push.status).to eq("planned")
      expect(push.problems).to include(a_hash_including("code" => "scopes_missing", "blocks" => false, "detail" => a_string_including("write_products, write_inventory, write_publications, write_translations")))
    end

    it "cannot become a write through a client that only reads, and a push needs a name" do
      prepared_for

      expect { described_class.new(by: by, client: reader, write: true) }.to raise_error(Shopify::ReadOnlyError, /Nothing was sent/)
      expect { described_class.new(by: " ", client: reader) }.to raise_error(ArgumentError)
      expect(shopify_requests).to be_empty
    end

    it "is stored as what it is: the database knows no dry run that wrote" do
      push = dry_run(prepared_for)

      expect { push.update!(status: "done") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { ShopPush.where(id: push.id).update_all(status: "done") }.to raise_error(ActiveRecord::StatementInvalid, /shop_pushes_dry_run_writes_nothing/)
    end

    it "records what the shop was found to have and the digest of what it would write" do
      prepared = prepared_for
      shop.products["gid://shopify/Product/7001"] = shop_product

      push = dry_run(prepared)

      expect(push.status).to eq("blocked")
      expect(push.matches).to eq([ {
        "product_id" => "gid://shopify/Product/7001", "title" => title, "status" => "ACTIVE", "basis" => "title", "sku" => nil, "bases" => %w[title similar], "skus" => [],
        "agreed" => {
          "studio" => "Dragon Studio", "studio_from" => "vendor", "name" => "Messmer", "name_from" => "character", "how" => "contains", "words" => %w[messmer], "whole" => true
        }
      } ])
      expect(push.plan_digest).to eq(Shopify::ProductPlan.call(prepared.reload).digest)
    end
  end

  # The admin interface writes only on a dry run a person looked at and
  # confirmed (docs/SHOPIFY.md, "In the admin interface").
  describe "a write that confirms a preview" do
    def confirmed(prepared, preview, seal: no_seal) = described_class.new(by: by, client: writer, seal: seal, write: true).call(prepared, confirms: preview)

    it "goes ahead while the preview holds" do
      prepared = prepared_for
      preview = dry_run(prepared)

      push = confirmed(prepared, preview, seal: seal_with)

      expect(push).to have_attributes(status: "done", dry_run: false, action: "create", plan_digest: preview.plan_digest)
      expect(shop.mutations.map(&:first)).to start_with("CreateProduct")
    end

    it "sends nothing, not even a query, once a decision was made after the preview" do
      prepared = prepared_for
      preview = dry_run(prepared)
      Imports::Decisions.new(prepared, by: by).flag("Look again.")
      Imports::Decisions.new(prepared, by: by).finish_review
      shopify_requests.clear

      push = confirmed(prepared, preview)

      expect(push).to have_attributes(status: "blocked", dry_run: false, steps: [], action: nil)
      expect(push.problems).to eq([ { "code" => "preview_outdated", "detail" => "Somebody changed something on this page after the dry run. Make the dry run again.", "blocks" => true } ])
      expect(shopify_requests).to be_empty
    end

    it "sends nothing when the product would be written otherwise than the preview showed" do
      prepared = prepared_for
      preview = dry_run(prepared)
      prepared.variants.first.update_columns(price_eur: prepared.variants.first.price_eur + 10)

      push = confirmed(prepared, preview)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include({ "code" => "preview_outdated", "detail" => "The product changed after this dry run. Make the dry run again.", "blocks" => true })
      expect(shop.mutations).to be_empty
    end

    it "cannot rest twice on one preview: the second finds the product pushed since" do
      prepared = prepared_for
      preview = dry_run(prepared)
      confirmed(prepared, preview, seal: seal_with)
      shop.mutations.clear

      again = confirmed(prepared, preview)

      expect(again.status).to eq("blocked")
      expect(again.problems.sole["detail"]).to eq("There is a newer dry run or push of this product. Use the latest one.")
      expect(shop.mutations).to be_empty
      expect(shop.products.size).to eq(1)
    end
  end

  describe "a new product" do
    it "is created as a draft, linked at once, completed and read back" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with)

      expect(push).to have_attributes(status: "done", dry_run: false, action: "create", shopify_product_id: shop.product["id"])
      expect(steps(push)).to eq([ %w[create_product ok], %w[images ok], %w[translations ok], %w[sales_channels ok], %w[selling_plan ok] ])
      expect(shop.product).to include("title" => title, "status" => "DRAFT", "tags" => [ "SMM" ], "templateSuffix" => "free-shipping-product", "vendor" => "Dragon Studio")
      expect(shop.product.dig("mediaCount", "count")).to eq(prepared.approved_images.size)
      expect(shop.product["variants"]["nodes"].sole).to include("sku" => sku, "inventoryPolicy" => "DENY", "stock" => [ { "locationId" => "gid://shopify/Location/11", "name" => "available", "quantity" => 2 } ])
      expect(shop.product["metafields"]["nodes"].map { |field| field["key"] }).to include("franchise", "manufacturer", "scale", "edition", "warehouse_location", "release_date", "edition_size", "category")
      expect(shop.translations[shop.product["id"]]["de"]).to include("title" => "Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio", "body_html" => a_string_starting_with("<h3>"))
      expect(shop.translations[shop.product["id"]]["fr"].keys).to eq(%w[title body_html])
      expect(shop.product["resourcePublicationsV2"]["nodes"].map { |node| node.dig("publication", "id") }).to eq(%w[gid://shopify/Publication/21 gid://shopify/Publication/22])
      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: shop.product["id"], origin: "created", linked_by: by, title: title)
      expect(push.problems.select { |problem| problem["blocks"] }).to be_empty
    end

    it "is never given stock twice and never created twice: a second push finds it linked and has nothing to add" do
      prepared = prepared_for
      seal = seal_with
      write(prepared, seal: seal)
      created = shop.product["id"]
      shop.mutations.clear

      again = write(prepared, seal: seal)

      expect(again).to have_attributes(status: "done", action: "complete", shopify_product_id: created, steps: [])
      expect(shop.mutations).to be_empty
      expect(shop.products.keys).to eq([ created ])
      expect(@seal_append).to have_been_made.once
    end

    it "is not linked when the shop refuses to create it, and nothing else is sent" do
      prepared = prepared_for
      shop.refuse("CreateProduct", "Title has already been taken", field: %w[input title])

      push = write(prepared)

      expect(push.status).to eq("failed")
      expect(push.steps).to eq([ { "name" => "create_product", "status" => "refused", "operation" => "CreateProduct", "variables" => step(push, "create_product")["variables"],
                                   "errors" => [ { "field" => %w[input title], "message" => "Title has already been taken", "code" => "INVALID" } ],
                                   "about" => { "category" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" } } ])
      expect(shop.mutations.map(&:first)).to eq(%w[CreateProduct])
      expect(prepared.reload.shop_product).to be_nil
    end

    it "keeps a step the shop refused, goes on with the others, and a later push adds only what is missing" do
      prepared = prepared_for
      seal = seal_with
      shop.refuse("Publish", "Publication is not available")

      push = write(prepared, seal: seal)

      expect(push.status).to eq("failed")
      expect(steps(push)).to eq([ %w[create_product ok], %w[images ok], %w[translations ok], %w[sales_channels refused], %w[selling_plan ok] ])
      expect(step(push, "sales_channels")["errors"]).to eq([ { "message" => "Publication is not available", "code" => "INVALID" } ])
      expect(codes(push)).to include("still_missing")
      expect(prepared.reload.shop_product).to be_created

      shop.instance_variable_get(:@refused).clear
      shop.mutations.clear
      again = write(prepared, seal: seal)

      expect(again).to have_attributes(status: "done", action: "complete")
      expect(shop.mutations.map(&:first)).to eq(%w[Publish])
    end

    it "does not take an accepted request for proof: what the shop did not keep is found when the product is read back" do
      prepared = prepared_for
      shop.forget("Publish")

      push = write(prepared, seal: seal_with)

      expect(steps(push)).to include(%w[sales_channels ok])
      expect(push.status).to eq("incomplete")
      expect(push.problems.select { |problem| problem["code"] == "still_missing" }.map { |problem| problem["detail"] }).to eq([
        "publication: Online Store is still missing after the write.", "publication: Shop is still missing after the write."
      ])
    end

    it "is created with Shopify's standard category, which is read back" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with)

      expect(shop.sent("CreateProduct").sole.dig("input", "category")).to eq("gid://shopify/TaxonomyCategory/ae-2-2")
      expect(shop.product["category"]).to eq(ShopifyHelpers::STANDARD_CATEGORY)
      expect(push.status).to eq("done")
    end

    it "is not done when the shop did not keep the standard category, and the category is not sent again" do
      prepared = prepared_for
      shop.lose_category!

      push = write(prepared, seal: seal_with)

      expect(push.status).to eq("incomplete")
      expect(push.problems).to include({
        "code" => "differs_after_write", "blocks" => false,
        "detail" => "product.category: the shop has \"(none)\", the plan says \"Arts & Entertainment > Hobbies & Creative Arts > Collectibles\"."
      })
      expect(shop.mutations.map(&:first).count("CreateProduct")).to eq(1)
      expect(JSON.generate(shop.mutations.drop(1))).not_to include("TaxonomyCategory")
    end

    it "is not created where Shopify's taxonomy had no category with the owner's full name" do
      prepared = prepared_for
      ShopReference.where(kind: "taxonomy_category").update_all(
        shop_id: "taxonomy_category/#{Shopify::ProductPlan::STANDARD_CATEGORY}", data: { "search" => "Collectibles", "found" => 0, "ids" => [] }
      )

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(push.problems.select { |problem| problem["blocks"] }.map { |problem| problem["code"] }).to eq(%w[product_category_missing])
      expect(shop.mutations).to be_empty
      # A reading that looked and found nothing is not read again by every push.
      expect(shopify_operations).not_to include(start_with("Reference"))
    end

    it "gets its options and their names in every language when its variants differ" do
      # The shop's editions the option values are read against (#73).
      store_shop_values(editions: %w[Regular Naughty])
      prepared = prepared_for(scale: "1:4, 1:6", variants: [
        { variant_key: "regular", options: { "Edition" => "Regular", "Scale" => "1/6" }, full_price: BigDecimal("300") },
        { variant_key: "naughty", options: { "Edition" => "Naughty", "Scale" => "1/4 Scale" }, full_price: BigDecimal("520") }
      ])
      push = write(prepared, seal: seal_with)
      input = shop.sent("CreateProduct").sole["input"]

      expect(push.status).to eq("done")
      expect(input["productOptions"]).to eq([
        { "name" => "Edition", "values" => [ { "name" => "Regular" }, { "name" => "Naughty" } ] }, { "name" => "Scale", "values" => [ { "name" => "1:6" }, { "name" => "1:4" } ] }
      ])
      expect(input["variants"].map { |variant| variant["optionValues"] }).to eq([
        [ { "optionName" => "Edition", "name" => "Regular" }, { "optionName" => "Scale", "name" => "1:6" } ],
        [ { "optionName" => "Edition", "name" => "Naughty" }, { "optionName" => "Scale", "name" => "1:4" } ]
      ])
      scale = shop.product["options"].detect { |option| option["name"] == "Scale" }
      expect(shop.translations[scale["id"]]).to eq("de" => { "name" => "Maßstab" }, "fr" => { "name" => "Échelle" })
      expect(shop.product["variants"]["nodes"].map { |variant| variant["stock"].sole["quantity"] }).to eq([ 2, 2 ])
    end
  end

  describe "what stands in the way" do
    it "is whatever blocks the plan: nothing is sent for a product a person paused" do
      prepared = prepared_for
      Imports::Decisions.new(prepared, by: by).pause("Wait.")

      push = write(prepared)

      expect(push).to have_attributes(status: "blocked", steps: [])
      expect(codes(push)).to include("on_hold")
      expect(shop.mutations).to be_empty
    end

    it "is a product the shop has under the same title: it is linked first, never created beside it" do
      prepared = prepared_for
      shop.products["gid://shopify/Product/7001"] = shop_product

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("title_in_shop")
      expect(shop.mutations).to be_empty
      expect(shop.products.size).to eq(1)
    end

    it "is an app without the scopes: a write is not begun that would be refused halfway" do
      prepared = prepared_for({ scopes: Shopify::Scopes::INSPECTION + %w[write_products] })

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include(a_hash_including("code" => "scopes_missing", "blocks" => true, "detail" => a_string_including("write_inventory, write_publications, write_translations")))
      expect(shop.mutations).to be_empty
    end

    it "is another process working on the product" do
      prepared = prepared_for
      allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)

      expect { write(prepared) }.to raise_error(Imports::Busy)
      expect(ShopPush.count).to eq(0)
    end

    it "is a shop that cannot be reached: recorded, and nothing is half done" do
      prepared = prepared_for
      stub_request(:post, shopify_url).to_return(status: 500, body: "")

      push = write(prepared)

      expect(push).to have_attributes(status: "failed", dry_run: false)
      expect(push.steps.sole).to include("name" => "shop", "status" => "failed")
      expect(prepared.reload.shop_product).to be_nil
    end
  end

  # #104: one complete reading of the shop's products for one run.
  describe "the reading of the shop's products" do
    def catalogue_reads = shopify_operations.count("ShopCatalogue")

    it "is made once by a write that creates, whose plans share it, and anew by the next run of the same push" do
      prepared = prepared_for
      push = described_class.new(by: by, client: writer, seal: no_seal, write: true)

      expect(push.call(prepared).action).to eq("create")
      expect(catalogue_reads).to eq(1)

      # The product another one of the shop is now: the second run sees it.
      shop.products["gid://shopify/Product/7001"] = shop_product
      expect(push.call(prepared.reload)).to have_attributes(status: "blocked", action: "complete")
      expect(catalogue_reads).to eq(2)
      expect(codes(ShopPush.last)).to include("title_in_shop")
    end

    it "is not that of the dry run a write confirms: a product that came in between stops the write" do
      prepared = prepared_for
      preview = dry_run(prepared)
      shop.products["gid://shopify/Product/7001"] = shop_product("title" => "Elden Ring - Impaler | Resin Statue | by Dragon Studio")

      push = described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared, confirms: preview)

      expect(preview.status).to eq("planned")
      expect(push.status).to eq("blocked")
      expect(push.problems.select { |problem| problem["blocks"] }.sole).to include("code" => "similar_in_shop", "detail" => a_string_including("the supplier's name \"Messmer the Impaler\" (\"impaler\")"))
      expect(shop.mutations).to be_empty
    end

    it "stops a creation where it is not complete: a dry run and a write are blocked, the reading is a step, and nothing is sent" do
      prepared = prepared_for
      shop.uncounted = 1
      why = "The shop's products were not read completely: the shop counts 1, and 0 were read."

      [ dry_run(prepared), write(prepared) ].each do |push|
        expect(push).to have_attributes(status: "blocked", action: "create", matches: nil, shop_not_read?: true, steps_after_readings: [])
        expect(push.blockers.sole).to include("code" => "shop_not_read", "detail" => a_string_starting_with("#{why} Whether the shop has another product like this one is not known"))
        expect(push.steps.sole).to include("name" => "shop_products", "status" => "skipped", "operation" => "ShopCatalogue", "errors" => [ { "message" => a_string_starting_with(why) } ])
      end
      expect(Shopify::PushReport.text(ShopPush.last, prepared)).to include("skipped  shop_products   ShopCatalogue: not read completely\n           #{why}")
      expect(shop.mutations).to be_empty
      expect(ShopProduct.count).to eq(0)
    end

    it "stops the completion and the activation of a linked product where it is not complete" do
      prepared = prepared_for
      write(prepared)
      shop.mutations.clear
      shop.uncounted = 1

      completion = write(prepared.reload)
      activation = described_class.new(by: by, client: writer, seal: no_seal, write: true, activate: true).call(prepared.reload)

      expect([ completion, activation ].map { |push| [ push.action, push.status, push.blockers.map { |problem| problem["code"] } ] }).to eq([
        [ "complete", "blocked", %w[shop_not_read] ], [ "activate", "blocked", %w[shop_not_read] ]
      ])
      expect(shop.mutations).to be_empty
    end

    it "is not complete where it lacks a product the import just created: another one is not created, and the first goes on" do
      first = prepared_for
      write(first)
      shop.unlisted << shop.product["id"]
      second = prepare(supplier_listing(**attributes, studio: "Prime 1 Studio")).prepared
      shop.mutations.clear

      push = write(second.reload)

      expect(push.status).to eq("blocked")
      expect(push.blockers.sole).to include("code" => "shop_not_read", "detail" => a_string_including("#{shop.product['id']}, which the import created within the last hour"))
      expect(shop.mutations).to be_empty
      expect(dry_run(first.reload)).to have_attributes(status: "planned", action: "complete")

      travel(61.minutes) { expect(codes(dry_run(second.reload))).not_to include("shop_not_read") }
    end

    it "blocks where the request for it failed, and ends the run where the shop refuses it" do
      prepared = prepared_for
      shop.on("ShopCatalogue") { raise Faraday::ConnectionFailed, "reset" }
      expect(dry_run(prepared).blockers.sole).to include("code" => "shop_not_read", "detail" => a_string_including("not read completely: The request to Shopify failed"))

      allow(shop).to receive(:answer).and_wrap_original do |original, body|
        Shopify::Document.name(body["query"]) == "ShopCatalogue" ? { status: 403, body: "{}" } : original.call(body)
      end
      { "blocked" => dry_run(prepared), "failed" => write(prepared) }.each do |status, push|
        expect(push).to have_attributes(status: status, problems: [])
        expect(push.steps.sole).to include("name" => "shop", "status" => "failed", "errors" => [ { "message" => "Shopify rejected the access token (HTTP 403)." } ])
      end
      expect(shop.mutations).to be_empty
    end
  end

  describe "what breaks on the way" do
    it "does not lose the steps that were sent before it: they are recorded, and the error is not swallowed" do
      prepared = prepared_for
      allow(Shopify::Completion).to receive(:call).and_raise(NoMethodError, "something unforeseen")

      expect { write(prepared) }.to raise_error(NoMethodError)

      push = ShopPush.sole
      expect(push).to have_attributes(status: "failed", dry_run: false, shopify_product_id: shop.product["id"])
      expect(steps(push)).to eq([ %w[create_product ok], %w[push failed] ])
      expect(prepared.reload.shop_product).to be_created
    end

    # Heroku stops a dyno with SIGTERM (#28): a write stopped halfway is
    # recorded with what it sent, once, and the signal goes on.
    it "records a write a signal stopped, once, and lets the signal go on" do
      prepared = prepared_for
      shop.on("RegisterTranslations") { raise SignalException, "TERM" }

      expect { write(prepared) }.to raise_error(SignalException)

      push = ShopPush.sole
      expect(push).to have_attributes(status: "failed", dry_run: false, shopify_product_id: shop.product["id"])
      expect(steps(push).first).to eq(%w[create_product ok])
      expect(steps(push).last).to eq(%w[push failed])
      expect(step(push, "push")["errors"]).to eq([ { "message" => "The run was stopped by a signal (SignalException): what the request under way did is not known." } ])
      expect(prepared.reload.shop_product).to be_created
    end

    it "records a write a signal stopped in the creating call, though the shop's answer never came" do
      prepared = prepared_for
      shop.on("CreateProduct") { raise SignalException, "TERM" }

      expect { write(prepared) }.to raise_error(SignalException)

      expect(ShopPush.sole).to have_attributes(status: "failed", dry_run: false, shopify_product_id: nil)
      expect(steps(ShopPush.sole)).to eq([ %w[push failed] ])
      # The shop has it, unlinked: the next plan finds it by its SKU and title.
      expect(shop.products.size).to eq(1)
      expect(prepared.reload.shop_product).to be_nil
    end

    it "records a dry run a signal stopped as blocked: nothing was written" do
      prepared = prepared_for
      allow(Shopify::ProductPlan).to receive(:new).and_raise(Interrupt)

      expect { dry_run(prepared) }.to raise_error(Interrupt)

      expect(ShopPush.sole).to have_attributes(status: "blocked", dry_run: true)
      expect(shop.mutations).to be_empty
    end

    it "is an answer that names no product: nothing is linked to a guess, and the push says to look" do
      prepared = prepared_for
      shop.forget("CreateProduct")
      allow(shop).to receive(:accepted).and_return({ "product" => nil, "userErrors" => [] })

      push = write(prepared)

      expect(push.status).to eq("failed")
      expect(push.steps.sole).to include("name" => "create_product", "status" => "failed", "errors" => [ { "message" => a_string_including("named no ID") } ])
      expect(prepared.reload.shop_product).to be_nil
    end
  end

  describe "a studio the shop does not have" do
    it "is created with its name, visible, before the product, and the product points at it" do
      prepared = prepared_for(studio: "Cloudlslet Studio")
      push = write(prepared, seal: seal_with)

      expect(push.status).to eq("done")
      expect(steps(push).first(2)).to eq([ %w[create_entry ok], %w[create_product ok] ])
      expect(shop.sent("CreateEntry").sole).to eq("metaobject" => {
        "type" => "vendor_manufacturer", "fields" => [ { "key" => "name", "value" => "Cloudlslet Studio" } ], "capabilities" => { "publishable" => { "status" => "ACTIVE" } }
      })
      entry = shop.entries.sole
      expect(shop.product["metafields"]["nodes"]).to include({ "key" => "manufacturer", "type" => "metaobject_reference", "value" => entry["id"] })
      expect(shop.product["vendor"]).to eq("Cloudlslet Studio")
      expect(ShopReference.find_by(shop_id: entry["id"])).to have_attributes(kind: "entry", reference_type: "vendor_manufacturer", name: "Cloudlslet Studio")
      expect(codes(push)).not_to include("studio_to_create")
    end

    it "is shown in a dry run, with a product that waits for it" do
      prepared = prepared_for(studio: "Cloudlslet Studio")
      push = dry_run(prepared)

      expect(steps(push).first(2)).to eq([ %w[create_entry planned], %w[create_product planned] ])
      expect(step(push, "create_product").dig("variables", "input", "metafields")).to include(
        { "namespace" => "hsmc_meta", "key" => "manufacturer", "type" => "metaobject_reference", "value" => "(the new entry)" }
      )
      expect(codes(push)).to include("studio_to_create")
      expect(shop.entries).to be_empty
      expect(ShopReference.where(reference_type: "vendor_manufacturer").count).to eq(2)
    end

    # #159: the note informs the person; what their push reads, sends and allows is what it was.
    it "is created by a person's push also where the shop has one with nearly the same name, which the dry run names" do
      prepared = prepared_for(studio: "Dragn Studio")
      push = dry_run(prepared)
      expect(push.status).to eq("planned")
      expect(push.problems).to include(a_hash_including("code" => "studio_alike", "blocks" => false, "detail" => "The shop has the studio \"Dragon Studio\", which may be \"Dragn Studio\": one letter is different."))

      expect(write(prepared, seal: seal_with).status).to eq("done")
      expect(shop.sent("CreateEntry").size).to eq(1)
      expect(shopify_operations).not_to include("PushEntries")
    end

    it "needs the scope for it, and no product is created without its studio" do
      prepared = prepared_for({ scopes: Shopify::Scopes::INSPECTION + Shopify::Scopes::WRITING }, studio: "Cloudlslet Studio")

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include(a_hash_including("code" => "scopes_missing", "detail" => a_string_including("write_metaobjects")))
      expect(shop.mutations).to be_empty
    end

    it "is not created when the shop's entries need more than a name" do
      prepared = prepared_for(studio: "Cloudlslet Studio")
      allow(shop).to receive(:push_entry_type).and_return({ "metaobjectDefinitionByType" => {
        "displayNameKey" => "name", "fieldDefinitions" => [ { "key" => "name", "required" => true }, { "key" => "country", "required" => true } ]
      } })

      push = write(prepared)

      expect(push.status).to eq("failed")
      expect(push.steps.sole).to include("name" => "create_entry", "status" => "failed", "errors" => [ { "message" => "A vendor_manufacturer entry needs more than a name (country): create \"Cloudlslet Studio\" in the shop." } ])
      expect(shop.mutations).to be_empty
    end
  end

  describe "a product the shop already has" do
    # The Messmer of the shop without SKU, with one metafield, on one channel, in the instalment plan.
    def existing(**changes)
      shop_product(metafields: [ { "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" } ], groups: [ group ], **changes)
    end

    def linked(prepared, product)
      shop.products[product["id"]] = product
      shop.translations[product["id"]]["de"].merge!("title" => "Titel", "body_html" => "<p>Text</p>")
      shop.translations[product["id"]]["fr"].merge!("title" => "Titre", "body_html" => "<p>Texte</p>")
      Imports::Decisions.new(prepared, by: by).link_shop_product(product["id"], basis: "title")
    end

    it "is completed: what it lacks is added, and nothing it has is sent again" do
      prepared = prepared_for
      linked(prepared, existing)

      push = write(prepared)

      expect(push).to have_attributes(status: "done", action: "complete", shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID)
      expect(steps(push)).to eq([ %w[variants ok], %w[metafields ok], %w[sales_channels ok] ])
      expect(shop.mutations.map(&:first)).to eq(%w[UpdateVariants SetMetafields Publish])
      expect(shop.sent("UpdateVariants").sole).to eq("productId" => ShopifyHelpers::SHOP_PRODUCT_ID, "variants" => [ { "id" => "gid://shopify/ProductVariant/7201", "inventoryItem" => { "sku" => sku } } ])
      expect(shop.sent("SetMetafields").sole["metafields"].map { |field| field.values_at("ownerId", "key") }).to all(start_with(ShopifyHelpers::SHOP_PRODUCT_ID))
      expect(shop.sent("SetMetafields").sole["metafields"].map { |field| field["key"] }).not_to include("franchise")
      expect(shop.sent("Publish").sole["input"]).to eq([ { "publicationId" => "gid://shopify/Publication/22" } ])
    end

    it "keeps its title, status, price, cost and stock: none of them is in anything that is sent" do
      prepared = prepared_for
      linked(prepared, existing(title: "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", status: "ACTIVE"))

      write(prepared)

      expect(shop.product).to include("title" => "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", "status" => "ACTIVE")
      expect(shop.product["variants"]["nodes"].sole).to include("price" => "600.00", "inventoryItem" => a_hash_including("unitCost" => { "amount" => "322.52" }))
      expect(JSON.generate(shop.mutations)).not_to include("inventoryQuantities", "\"price\"", "\"status\"", "\"title\"", "CreateProduct")
    end

    # Owner, 2026-12-11 (#58): the standard category is for new products only.
    it "gets no standard category where it has none: none is sent, and none is listed" do
      prepared = prepared_for
      linked(prepared, existing)

      push = write(prepared)

      expect(push).to have_attributes(status: "done", action: "complete")
      expect(JSON.generate(shop.mutations)).not_to include("TaxonomyCategory")
      expect(JSON.generate(push.problems)).not_to include("product.category", "TaxonomyCategory")
      expect(shop.product["category"]).to be_nil
    end

    it "keeps the category it has: none is sent, and no difference is listed" do
      scale_models = taxonomy_category("ae-2-2-8", "Arts & Entertainment > Hobbies & Creative Arts > Collectibles > Scale Models")
      prepared = prepared_for
      linked(prepared, existing("category" => scale_models))

      push = write(prepared)

      expect(push).to have_attributes(status: "done", action: "complete")
      expect(JSON.generate(shop.mutations)).not_to include("TaxonomyCategory")
      expect(JSON.generate(push.problems)).not_to include("product.category", "TaxonomyCategory")
      expect(shop.product["category"]).to eq(scale_models)
    end

    it "is not created again when it is gone from the shop" do
      prepared = prepared_for
      Imports::Decisions.new(prepared, by: by).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("shop_product_missing")
      expect(shop.mutations).to be_empty
      expect(shop.products).to be_empty
    end

    # #171: what stops a push before it reads the product hid that the product is gone, and the lists went on saying "Draft".
    describe "that something else stops the push of, before it reads the product" do
      let(:id) { ShopifyHelpers::SHOP_PRODUCT_ID }

      # Linked, read as a draft, and deleted in the shop since.
      def deleted
        prepared = prepared_for
        linked(prepared, existing("status" => "DRAFT"))
        expect(dry_run(prepared.reload)).to have_attributes(product_status: "DRAFT", status: "planned")
        shop.products.delete(id)
        shopify_requests.clear
        prepared
      end

      def in_the_way(push) = push.blockers.map { |problem| problem["code"] }
      def says(prepared) = ShopPush.latest_state(prepared).then { |push| [ push.status_of(id), push.missing?(id) ] }

      it "is recorded as gone while a person paused it, by a dry run and by a write, and nothing is sent" do
        prepared = deleted
        Imports::Decisions.new(prepared, by: by).pause(note: "later")

        [ dry_run(prepared), write(prepared) ].each do |push|
          expect(push).to have_attributes(status: "blocked", action: "complete", product_status: nil)
          expect(in_the_way(push)).to eq(%w[on_hold shop_product_missing])
          expect(push.blockers.last["detail"]).to eq("The shop no longer has #{id}. It is not created again: a person decides what becomes of the product.")
          expect(says(prepared)).to eq([ nil, true ])
        end
        expect(sent_operations).to eq([ "query" ])
        expect(Admin::ShopLinks.for_prepared([ prepared.id ]).fetch(prepared.id)).to be_gone
      end

      it "is recorded as gone where a person made it again by hand, with the SKU" do
        prepared = deleted
        again = "gid://shopify/Product/7999"
        shop.products[again] = shop_product(id: again, title: "Made by hand", variants: [ shop_variant("sku" => prepared.variants.sole.sku) ])

        push = dry_run(prepared)

        expect(push.status).to eq("blocked")
        expect(codes(push)).to include("sku_in_shop", "shop_product_missing")
        expect(says(prepared)).to eq([ nil, true ])
      end

      it "is not called gone where the shop did not answer whether it has it, and the push says what it said before" do
        prepared = deleted
        Imports::Decisions.new(prepared, by: by).pause(note: "later")

        { "a failed request" => { status: 500, body: "" }, "an error beside the data" => shopify_ok({ "product" => nil }).then { |answer| answer.merge(body: JSON.generate(JSON.parse(answer[:body]).merge("errors" => [ { "message" => "Internal error" } ]))) },
          "an answer without the product" => shopify_ok({}) }.each do |name, answer|
          shop.respond("LinkedProduct", answer)
          push = dry_run(prepared)

          expect([ push.status, in_the_way(push), push.steps ]).to eq([ "blocked", %w[on_hold], [] ]), name
          expect(says(prepared)).to eq([ "DRAFT", false ]), name
        end
      end

      it "is not asked for where the shop's products could not be read, nor in a maintenance run, nor without a link" do
        prepared = deleted
        asked = -> { shopify_requests.map { |body| Shopify::Document.name(body["query"]) }.include?("LinkedProduct") }
        shop.uncounted = 1
        expect(codes(dry_run(prepared))).to include("shop_not_read")
        shop.uncounted = 0
        Imports::Decisions.new(prepared, by: by).pause(note: "later")
        expect(codes(described_class.new(by: by, client: reader, seal: no_seal, maintain: true).call(prepared))).to eq(%w[shop_product_missing])
        prepared.shop_product.destroy!
        dry_run(prepared.reload)

        expect(asked.call).to be(false)
      end

      it "is asked for before an activation is refused, and never by a maintenance run whose dry run no longer holds" do
        prepared = deleted
        prepared.shop_product.update_columns(origin: "existing")
        activation = described_class.new(by: by, client: reader, seal: no_seal, activate: true).call(prepared)
        expect(in_the_way(activation)).to eq(%w[not_created_by_import shop_product_missing])

        # A preview of a plan that would write something else by now.
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: by, plan_digest: "another", finished_at: Time.current,
                                               steps: [ { "name" => "stock", "status" => "planned" } ])
        maintenance = described_class.new(by: by, client: writer, seal: no_seal, maintain: true, write: true).call(prepared.reload, confirms: preview)
        expect(maintenance.blockers.first["detail"]).to eq(Shopify::Preview::CHANGED)
        expect(in_the_way(maintenance)).to eq(%w[preview_outdated])
      end

      # A push that read the product to the end lifts a doubt (Shopify::PushAndActivate.lifted?); this one did not.
      it "that the shop still has is as before: blocked for its reason, and no status is recorded" do
        prepared = prepared_for
        linked(prepared, existing("status" => "DRAFT"))
        Imports::Decisions.new(prepared.reload, by: by).pause(note: "later")

        push = dry_run(prepared)
        expect([ push.status, push.product_status, in_the_way(push) ]).to eq([ "blocked", nil, %w[on_hold] ])
      end
    end
  end

  # The owner, 2026-12-09: SKUs written under an older rule may be corrected,
  # and only those the import wrote itself.
  describe "a SKU the import wrote itself" do
    def replacing(prepared) = described_class.new(by: by, client: writer, seal: no_seal, write: true, replace_own_skus: true).call(prepared)

    # A product the import created, whose prepared SKU has changed since.
    def created_then_renamed
      prepared = prepared_for
      write(prepared, seal: seal_with)
      variant = prepared.variants.sole
      variant.correct(sku: "dragon-studio-messmer-2.0")
      variant.save!
      shop.mutations.clear
      prepared
    end

    it "stays in the shop unless the run was told to replace it" do
      prepared = created_then_renamed

      push = write(prepared)

      expect(push).to have_attributes(status: "done", steps: [])
      expect(shop.mutations).to be_empty
      expect(shop.product["variants"]["nodes"].sole["sku"]).to eq(sku)
    end

    it "gives way to the planned one when the run was told to, and nothing else of the variant is sent" do
      prepared = created_then_renamed

      push = replacing(prepared)

      expect(push).to have_attributes(status: "done", action: "complete")
      expect(steps(push)).to eq([ %w[variants ok] ])
      variant = shop.product["variants"]["nodes"].sole
      expect(shop.sent("UpdateVariants").sole).to eq("productId" => shop.product["id"], "variants" => [ { "id" => variant["id"], "inventoryItem" => { "sku" => "dragon-studio-messmer-2.0" } } ])
      expect(variant).to include("sku" => "dragon-studio-messmer-2.0", "stock" => [ { "locationId" => "gid://shopify/Location/11", "name" => "available", "quantity" => 2 } ])
      expect(ShopPush.skus_sent_to(shop.product["id"])).to eq([ sku, "dragon-studio-messmer-2.0" ])
      expect(push.problems).to include(a_hash_including(
        "code" => "own_sku_replaced", "blocks" => false,
        "detail" => "The SKU dragon-studio-messmer was written by the import and is as it was written: dragon-studio-messmer-2.0 takes its place."
      ))
    end

    it "is shown by a dry run and not sent" do
      prepared = created_then_renamed

      push = described_class.new(by: by, client: reader, seal: no_seal, replace_own_skus: true).call(prepared)

      expect(push).to have_attributes(status: "planned", dry_run: true)
      expect(step(push, "variants")).to include("status" => "planned", "operation" => "UpdateVariants")
      expect(shop.mutations).to be_empty
    end

    it "is not replaced once a person changed it in the shop" do
      prepared = created_then_renamed
      shop.product["variants"]["nodes"].sole["sku"] = "set-by-hand"

      push = replacing(prepared)

      expect(push).to have_attributes(status: "done", steps: [])
      expect(shop.mutations).to be_empty
      expect(shop.product["variants"]["nodes"].sole["sku"]).to eq("set-by-hand")
    end

    it "is not a SKU the shop's product had before the import came: that one stays, whatever the run was told" do
      prepared = prepared_for
      product = shop_product(
        variants: [ shop_variant("sku" => "dragon-messmer") ], groups: [ group ],
        metafields: [ { "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" } ]
      )
      shop.products[product["id"]] = product
      Imports::Decisions.new(prepared, by: by).link_shop_product(product["id"], basis: "title")

      push = replacing(prepared)

      expect(push.steps.map { |entry| entry["name"] }).not_to include("variants")
      expect(shop.sent("UpdateVariants")).to be_empty
      expect(shop.product["variants"]["nodes"].sole["sku"]).to eq("dragon-messmer")
    end

    it "is known from the pushes that were written and accepted, not from dry runs or refused steps" do
      prepared = prepared_for
      dry_run(prepared)
      shop.refuse("CreateProduct", "Title is too long")
      write(prepared)

      expect(ShopPush.pluck(:dry_run, :status)).to eq([ [ true, "planned" ], [ false, "failed" ] ])
      expect(ShopPush.all.flat_map(&:skus_sent)).to be_empty
    end
  end

  describe "the instalment plan" do
    it "is Seal's: the product's number is appended to the rule with the group's name, once" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with)

      expect(@seal_append.with { |request| JSON.parse(request.body) == { "id" => 4711, "product_variants" => [ { "product_id" => shop.product["id"][/\d+\z/], "variant_id" => nil } ] } }).to have_been_made.once
      expect(step(push, "selling_plan")).to include("status" => "ok", "operation" => "seal: append-product-variants")
      expect(shop.mutations.map(&:first)).not_to include("sellingPlanGroupAddProducts")
    end

    it "is left to a person when Seal is not configured: the product is written and stays incomplete" do
      prepared = prepared_for
      push = write(prepared)

      expect(push.status).to eq("incomplete")
      expect(step(push, "selling_plan")).to include("status" => "skipped", "errors" => [ { "message" => "Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand." } ])
      expect(push.problems).to include(a_hash_including("code" => "still_missing", "detail" => "selling_plan: Partial Payments (through Seal's API) is still missing after the write."))
      expect(a_request(:any, /sealsubscriptions/)).not_to have_been_made
    end

    it "is not guessed: without exactly one rule of that name nothing is appended" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with(name: "Partial Payments (old)"))

      expect(step(push, "selling_plan")["status"]).to eq("skipped")
      expect(@seal_append).not_to have_been_made
    end

    it "is only read in a dry run, and by a Seal client that may not write" do
      prepared = prepared_for

      expect(step(dry_run(prepared, seal: seal_with(writes: false)), "selling_plan")).to include("status" => "planned", "operation" => "seal: append-product-variants", "variables" => { "rule" => "4711", "product" => "(the new product)" })
      expect(@seal_append).not_to have_been_made

      push = write(prepared, seal: seal_with(writes: false))
      expect(step(push, "selling_plan")).to include("status" => "failed")
      expect(@seal_append).not_to have_been_made
    end
  end

  # A request the shop accepted proves nothing about an image: the shop
  # takes it at once and processes it afterwards.
  describe "the images after a write" do
    let(:waits) { [] }

    def write_and_wait(prepared, seal: seal_with)
      described_class.new(by: by, client: writer, seal: seal, write: true, sleeper: ->(seconds) { waits << seconds }).call(prepared)
    end

    it "are read until the shop has processed them, and the push is done then" do
      prepared = prepared_for
      # Still being processed at the first two readings after the write.
      shop.images_arrive("PROCESSING", become: "READY", after: 2)

      push = write_and_wait(prepared)

      expect(push.status).to eq("done")
      expect(waits).to eq([ 2, 3 ])
      expect(codes(push)).not_to include("images_processing", "image_failed")
    end

    it "do not wait at all when the shop was done at once" do
      push = write_and_wait(prepared_for)

      expect(push.status).to eq("done")
      expect(waits).to be_empty
    end

    it "leave the push incomplete when the shop gave up on one, and none is sent a second time" do
      prepared = prepared_for
      seal = seal_with
      shop.images_arrive("PROCESSING", become: "FAILED", after: 2)

      push = write_and_wait(prepared, seal: seal)

      expect(push.status).to eq("incomplete")
      expect(push.problems.detect { |problem| problem["code"] == "image_failed" }).to include(
        "blocks" => false, "detail" => a_string_starting_with("The shop could not process #{prepared.approved_images.size} of the product's #{prepared.approved_images.size} images (IMAGE_PROCESSING_FAILURE")
      )

      shop.mutations.clear
      again = write_and_wait(prepared, seal: seal)

      expect(shop.mutations).to be_empty
      # A later run did not send them: it reports what it sees and is not made incomplete by it.
      expect(again).to have_attributes(status: "done", action: "complete", steps: [])
      expect(codes(again)).to include("image_failed")
    end

    it "wait a minute and no longer: a push whose images are still being processed says so and is incomplete" do
      prepared = prepared_for
      shop.images_arrive("PROCESSING")

      push = write_and_wait(prepared)

      expect(waits).to eq(described_class::IMAGE_WAITS)
      expect(waits.sum).to eq(60)
      expect(push.status).to eq("incomplete")
      expect(push.problems.detect { |problem| problem["code"] == "images_processing" }["detail"]).to eq(
        "The shop is still processing #{prepared.approved_images.size} of the product's #{prepared.approved_images.size} images: read the shop again in a moment."
      )
    end

    it "are not waited for by a dry run, which only reports them" do
      prepared = prepared_for
      shop.images_arrive("PROCESSING")
      write_and_wait(prepared)
      waits.clear

      push = described_class.new(by: by, client: reader, seal: no_seal, sleeper: ->(seconds) { waits << seconds }).call(prepared)

      expect(waits).to be_empty
      expect(push).to have_attributes(status: "planned", dry_run: true)
      expect(codes(push)).to include("images_processing")
    end
  end

  describe "the starting stock" do
    it "is read back at the location it was sent to, right after the product was created" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with)

      expect(push.status).to eq("done")
      expect(shopify_requests.detect { |body| Shopify::Document.name(body["query"]) == "ProductStateStock" }["variables"]).to eq("id" => shop.product["id"], "location" => "gid://shopify/Location/11")
    end

    it "makes the push incomplete when the shop did not keep it, and is not sent again" do
      prepared = prepared_for
      seal = seal_with
      shop.lose_stock!

      push = write(prepared, seal: seal)

      expect(push.status).to eq("incomplete")
      expect(push.problems).to include({ "code" => "differs_after_write", "blocks" => false, "detail" => "variant.stock (#{sku}): the shop has no stock at Main Warehouse, the plan says 2." })

      shop.mutations.clear
      shopify_requests.clear
      again = write(prepared, seal: seal)

      expect(shop.mutations).to be_empty
      expect(again.status).to eq("done")
      expect(shopify_operations).not_to include("ProductStateStock")
    end

    it "is the shop's from then on: a unit that was sold is no difference to a later push" do
      prepared = prepared_for
      seal = seal_with
      write(prepared, seal: seal)
      shop.product["variants"]["nodes"].sole["stock"].sole["quantity"] = 1

      again = write(prepared, seal: seal)

      expect(again).to have_attributes(status: "done", steps: [])
      expect(codes(again)).not_to include("differs_after_write")
    end

    it "is recorded with the variant it was given to, right after the shop accepted the creating call: the import manages it from then on" do
      prepared = prepared_for
      push = write(prepared, seal: seal_with)

      node = shop.product["variants"]["nodes"].sole
      mapped = ShopVariant.sole
      expect(mapped).to have_attributes(
        prepared_variant: prepared.variants.sole, shop_product: prepared.reload.shop_product, shopify_variant_id: node["id"],
        inventory_item_id: node.dig("inventoryItem", "id"), basis: "created", sku: sku, location_id: "gid://shopify/Location/11", managed_by: by
      )
      expect(mapped).to be_managed
      expect(mapped.stock_entries.map { |entry| entry.slice(:reason, :quantity_before, :quantity_after, :change, :run_id) }).to eq(
        [ { "reason" => "starting_stock", "quantity_before" => 0, "quantity_after" => 2, "change" => 2, "run_id" => push.run_id } ]
      )
      expect(push.run_id).to be_present
      expect(mapped.offered).to eq(2)
    end

    it "is recorded from the reading when the creating call's answer named no variants" do
      prepared = prepared_for
      shop.define_singleton_method(:create_product) do |variables|
        answer = super(variables)
        answer["productSet"]["product"].delete("variants")
        answer
      end

      push = write(prepared, seal: seal_with)

      expect(push.status).to eq("done")
      expect(ShopVariant.sole).to be_managed
      expect(ShopVariant.sole.stock_entries.sole).to have_attributes(reason: "starting_stock", quantity_after: 2, run_id: push.run_id)
    end

    it "is not recorded by a dry run" do
      prepared = prepared_for
      dry_run(prepared)

      expect(ShopVariant.count).to eq(0)
      expect(StockEntry.count).to eq(0)
    end
  end

  # Owner, 2026-12-10. A draft becomes visible to customers by a run that
  # was told to activate, and only when the draft is what the plan says.
  describe "activating a draft" do
    def activation(prepared, write: false) = described_class.new(by: by, client: write ? writer : reader, seal: no_seal, write: write, activate: true).call(prepared)

    # A draft the import created and completed.
    def draft_for(**changes)
      prepared = prepared_for(**changes)
      expect(write(prepared, seal: seal_with).status).to eq("done")
      shop.mutations.clear
      shopify_requests.clear
      prepared
    end

    it "is a run of its own: a dry run shows the one thing it would send, and sends queries only" do
      prepared = draft_for

      push = activation(prepared)

      expect(push).to have_attributes(status: "planned", dry_run: true, action: "activate", shopify_product_id: shop.product["id"], product_status: "DRAFT")
      expect(push.steps).to eq([ { "name" => "activate", "status" => "planned", "operation" => "UpdateProduct", "variables" => { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } } ])
      expect(sent_operations).to eq(%w[query])
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "sends the status and nothing else, and reads it back" do
      prepared = draft_for

      push = activation(prepared, write: true)

      expect(push).to have_attributes(status: "done", dry_run: false, action: "activate", product_status: "ACTIVE")
      expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } ] ])
      expect(shop.product["status"]).to eq("ACTIVE")
      expect(push.problems.select { |problem| problem["blocks"] }).to be_empty
      expect(codes(push)).not_to include("channels_pending")
    end

    it "does not take the accepted request for proof: a product that is still a draft afterwards is not done" do
      prepared = draft_for
      shop.forget("UpdateProduct")

      push = activation(prepared, write: true)

      expect(push).to have_attributes(status: "incomplete", product_status: "DRAFT")
      expect(push.problems).to include({ "code" => "still_missing", "blocks" => false, "detail" => "status: the shop's product is draft after the write, not active." })
    end

    it "says which sales channel does not show the product yet" do
      prepared = draft_for
      shop.hold_back("gid://shopify/Publication/22")

      push = activation(prepared, write: true)

      expect(push.status).to eq("done")
      expect(push.problems).to include(a_hash_including("code" => "channels_pending", "blocks" => false, "detail" => a_string_ending_with("1 of its 2 sales channels do not show it as published yet: Shop.")))
    end

    it "creates nothing: a product the shop does not have yet is pushed first" do
      prepared = prepared_for

      push = activation(prepared, write: true)

      expect(push).to have_attributes(status: "blocked", action: "activate", steps: [])
      expect(push.problems).to include({ "code" => "nothing_to_activate", "blocks" => true, "detail" => "The shop has no product for this one yet: push it first. It is created as a draft." })
      expect(shop.mutations).to be_empty
      expect(shop.products).to be_empty
    end

    it "never touches the status of a product the shop had before the import met it" do
      prepared = prepared_for
      shop.products[ShopifyHelpers::SHOP_PRODUCT_ID] = shop_product(status: "DRAFT")
      Imports::Decisions.new(prepared, by: by).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")

      push = activation(prepared.reload, write: true)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("not_created_by_import")
      expect(shop.mutations).to be_empty
      expect(shop.products[ShopifyHelpers::SHOP_PRODUCT_ID]["status"]).to eq("DRAFT")
    end

    it "completes nothing: a draft that lacks something is not activated, and what it lacks is not added by this run" do
      prepared = prepared_for
      # Without Seal the instalment plan is not assigned: the draft stays incomplete.
      expect(write(prepared).status).to eq("incomplete")
      shop.mutations.clear

      push = activation(prepared, write: true)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include({ "code" => "draft_incomplete", "blocks" => true, "detail" => "The draft still lacks selling_plan: push it first. A draft is activated once nothing is missing." })
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "does not activate a draft that is not what the plan says: a price that rose since is for a person first" do
      prepared = draft_for
      variant = prepared.variants.first
      variant.update_columns(price_eur: variant.price_eur + 10)

      push = activation(prepared, write: true)

      expect(push.status).to eq("blocked")
      expect(push.problems.detect { |problem| problem["code"] == "draft_differs" }["detail"]).to start_with("The draft is not what the plan says in variant.price (the shop: #{(variant.price_eur - 10).to_i}.00; the plan: #{variant.price_eur.to_i}.00).")
      expect(shop.mutations).to be_empty
    end

    # A draft created before #58 has no category; one a person changed has another.
    it "does not activate a draft without the standard category, or with another: a person settles that" do
      prepared = draft_for
      shop.product["category"] = nil

      push = activation(prepared, write: true)

      expect(push.status).to eq("blocked")
      expect(push.problems.detect { |problem| problem["code"] == "draft_differs" }["detail"]).to start_with(
        "The draft is not what the plan says in product.category (the shop: (none); the plan: Arts & Entertainment > Hobbies & Creative Arts > Collectibles)."
      )
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "does not activate a draft that shows an image the plan no longer has" do
      prepared = draft_for
      Imports::Decisions.new(prepared, by: by).decide_image(prepared.approved_images.max_by(&:position), "excluded")

      push = activation(prepared.reload, write: true)

      expect(push.status).to eq("blocked")
      expect(push.problems.detect { |problem| problem["code"] == "draft_differs" }["detail"]).to include("media (the shop: #{prepared.approved_images.size + 1} images; the plan: #{prepared.approved_images.size} approved images)")
      expect(shop.mutations).to be_empty
    end

    it "does not activate a draft with an image the shop gave up on or is not finished with" do
      prepared = draft_for
      shop.product["media"].first["status"] = "FAILED"
      shop.product["media"].last["status"] = "PROCESSING"

      push = activation(prepared, write: true)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include({ "code" => "images_not_ready", "blocks" => true, "detail" => "Not every image of the draft is processed: image_failed, images_processing. A draft is activated once all of them are." })
      expect(shop.mutations).to be_empty
    end

    it "has nothing to do for a product that is active, and leaves one a person archived as it is" do
      prepared = draft_for
      shop.product["status"] = "ACTIVE"

      expect(activation(prepared)).to have_attributes(status: "planned", steps: [], product_status: "ACTIVE")
      active = activation(prepared, write: true)
      expect(active).to have_attributes(status: "done", steps: [])
      expect(codes(active)).to eq([ "selling_plan_through_seal", "already_active" ])

      shop.product["status"] = "ARCHIVED"
      archived = activation(prepared, write: true)

      expect(archived.status).to eq("blocked")
      expect(archived.problems).to include({ "code" => "not_a_draft", "blocks" => true, "detail" => "The shop's product is archived, not a draft: a person made it so, and it stays." })
      expect(shop.mutations).to be_empty
    end

    it "obeys what blocks every push: a product a person paused is not activated" do
      prepared = draft_for
      Imports::Decisions.new(prepared, by: by).pause("Wait for the studio.")

      push = activation(prepared.reload, write: true)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("on_hold")
      expect(shop.mutations).to be_empty
    end

    it "is not created again when the draft is gone from the shop" do
      prepared = draft_for
      shop.products.clear

      push = activation(prepared, write: true)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("shop_product_missing")
      expect(shop.mutations).to be_empty
    end

    it "is what the confirmed dry run was: a preview of a push confirms no activation, and the other way round" do
      prepared = prepared_for
      preview = dry_run(prepared)

      push = described_class.new(by: by, client: writer, seal: no_seal, write: true, activate: true).call(prepared, confirms: preview)

      expect(push).to have_attributes(status: "blocked", steps: [])
      expect(push.problems.sole["detail"]).to eq("The preview was of a push, and this is the other: read the shop again.")
      expect(shop.products).to be_empty

      expect(write(prepared, seal: seal_with).status).to eq("done")
      shop.mutations.clear
      preview = activation(prepared)
      push = described_class.new(by: by, client: writer, seal: no_seal, write: true).call(prepared, confirms: preview)

      expect(push.problems.sole["detail"]).to eq("The preview was of an activation, and this is the other: read the shop again.")
      expect(shop.mutations).to be_empty
    end

    it "goes ahead on the dry run of an activation a person confirmed" do
      prepared = draft_for
      preview = activation(prepared)

      push = described_class.new(by: by, client: writer, seal: no_seal, write: true, activate: true).call(prepared, confirms: preview)

      expect(push).to have_attributes(status: "done", action: "activate")
      expect(shop.product["status"]).to eq("ACTIVE")
    end

    it "is one thing or the other: a run does not activate and replace SKUs" do
      expect { described_class.new(by: by, client: reader, activate: true, replace_own_skus: true) }.to raise_error(ArgumentError, /not both/)
    end
  end

  # By the owner's decisions there are exactly four places (AGENTS.md): the
  # task, the job the confirmed admin action queues, and the scheduled run's
  # writer, for the drafts of the stages drafts and activate (#28; owner,
  # 2026-12-10: the automation also pushes products that have no problem),
  # the stock (#30) and the activations of the stage activate (owner,
  # 2026-12-17, #29). Each of these three builds both clients from what
  # Shopify::WriteConfirmation says, and nothing else. The fourth place is
  # the job of the page "Franchises" (owner, 2026-12-23, #115: "nach dem
  # Confirm soll ein Push an Shopify erfolgen"), which builds one client,
  # for the entry of one franchise, and no Seal client.
  it "builds a writing client nowhere but in the push task, the push job, the scheduled run's writer and the franchise job, and only for a confirmed write" do
    relative = ->(file) { Pathname(file).relative_path_from(Rails.root).to_s }
    sources = Dir[Rails.root.join("{app,lib,config}/**/*.{rb,rake,erb,yml}")].reject { |file| file.end_with?("shopify/client.rb", "seal/client.rb") }
    writing = sources.select { |file| File.read(file).match?(/allow_mutations|allow_writes/) }
    franchise_job = "app/jobs/franchise_push_job.rb"

    expect(writing.map(&relative).sort).to eq([ franchise_job, "app/jobs/shop_push_job.rb", "app/services/imports/automation/writer.rb", "lib/tasks/shopify.rake" ])
    writing.each do |file|
      source = File.read(file)
      both = relative.call(file) != franchise_job
      expect(source.scan(/allow_(?:mutations|writes)/).size).to eq(both ? 2 : 1)
      expect(source.scan(/allow_(?:mutations|writes): (\w+)\)/).flatten).to eq(both ? %w[confirmed confirmed] : %w[confirmed])
      expect(source.scan(/^\s*confirmed = .*$/).map(&:strip)).to contain_exactly(end_with("confirmation.confirmed?"))
    end

    # The fourth place writes one thing: the entry of one franchise, with a
    # client for Shopify and none for Seal. Its confirmation names a
    # franchise and no product, the job has one caller, the confirmed
    # action of the page "Franchises", and the service that sends the
    # creation has one caller, the job: no schedule, no push, no reading,
    # no scheduled run.
    job = File.read(Rails.root.join(franchise_job))
    expect(job).to include("allow_mutations: confirmed").and include("Shopify::WriteConfirmation.new(by: by, franchise:")
    expect(job).not_to match(/allow_writes|Seal::|products:|Shopify::Push\b|retry_on/)
    queuing_entries = sources.select { |file| File.read(file).match?(/FranchisePushJob\s*\.\s*(?:perform|set|new)|class:\s*FranchisePushJob/) }
    expect(queuing_entries.map(&relative)).to eq([ "app/controllers/admin/franchises_controller.rb" ])
    expect(File.read(queuing_entries.sole).scan(/FranchisePushJob\s*\.\s*\w+/)).to eq([ "FranchisePushJob.perform_later" ])
    expect(sources.select { |file| File.read(file).match?(/ShopEntry\s*\.\s*new/) }.map(&relative)).to eq([ franchise_job ])
    creating = sources.select { |file| File.read(file).include?("Mutations::CREATE_ENTRY") }.map(&relative).sort
    expect(creating).to eq([ "app/services/franchises/shop_entry.rb", "app/services/shopify/push.rb" ])
    expect(Dir[Rails.root.join("app/services/imports/automation/**/*.rb")].push(Rails.root.join("config/recurring.yml").to_s).select { |file| File.read(file).match?(/Franchises::|FranchisePush/) }).to be_empty

    # The third place writes only for what the owner released, each kind
    # under its own release: the drafts in the stages drafts and activate,
    # the stock under IMPORT_AUTOMATION_STOCK, the prices under
    # IMPORT_AUTOMATION_PRICES, the activations in the stage activate. It replaces nothing, it activates only for the activations,
    # the drafts and the activations maintain nothing, and each kind has one
    # caller, which the scheduled run calls in the task's process: not from
    # a job, not from a recurring task.
    automation = ->(name) { File.read(Rails.root.join("app/services/imports/automation/#{name}.rb")) }
    writer = automation.call("writer")
    expect(writer.scan(/^\s*confirmed = .*$/).sole).to include("RELEASES.fetch(kind).call")
    expect(Imports::Automation::Writer::RELEASES.keys).to eq(%i[draft stock prices activation])
    expect(writer.scan(/FeedSettings\.(\w+\??)/).flatten.uniq - %w[import_automation_shop]).to eq(
      %w[import_automation_creates_drafts? import_automation_keeps_stock? import_automation_keeps_prices? import_automation_activates?]
    )
    # The prices are written by their own kind and by no other, the ends of discounts alone too.
    expect(writer.scan(/\bvalues:.*?(?=,)/)).to eq([ "values: kind == :prices ? (ends_alone ? Shopify::Maintenance::ENDS_ALONE : Shopify::Maintenance::BY_ITSELF) : false" ])
    expect(writer.scan(/\bmaintain:.*?\)/)).to eq([ "maintain: %i[stock prices].include?(kind)" ])
    expect(writer.scan(/\bactivate:.*?(?=,)/)).to eq([ "activate: kind == :activation" ])
    expect(writer).not_to match(/\breplace_own_skus:/)
    expect(%w[drafts maintenances prices activations].map(&automation)).to all(satisfy { |source| !source.match?(/\b(?:activate|replace_own_skus):/) })
    expect(%w[drafts activations].map(&automation)).to all(satisfy { |source| !source.match?(/\bmaintain:/) })
    expect(sources.select { |file| File.read(file).match?(/Writer\s*\.\s*new/) }.map(&relative).sort).to eq(
      %w[app/services/imports/automation/activations.rb app/services/imports/automation/drafts.rb app/services/imports/automation/maintenances.rb
         app/services/imports/automation/prices.rb]
    )
    expect(sources.select { |file| File.read(file).match?(/\.draft\(/) }.map(&relative)).to eq([ "app/services/imports/automation/drafts.rb" ])
    expect(sources.select { |file| File.read(file).match?(/\.stock\(/) }.map(&relative)).to eq([ "app/services/imports/automation/maintenances.rb" ])
    expect(sources.select { |file| File.read(file).match?(/@writer\.prices\(/) }.map(&relative)).to eq([ "app/services/imports/automation/prices.rb" ])
    expect(sources.select { |file| File.read(file).match?(/BY_ITSELF = :|values(?::| ==) .*BY_ITSELF|:by_itself\b/) }.map(&relative).sort).to eq(
      %w[app/services/imports/automation/dry_runs.rb app/services/imports/automation/writer.rb app/services/shopify/maintenance.rb app/services/shopify/push.rb]
    )
    expect(sources.select { |file| File.read(file).match?(/\bPrices\s*\.\s*new/) }.map(&relative)).to eq([ "app/services/imports/automation/run.rb" ])
    expect(sources.select { |file| File.read(file).match?(/\.activation\(/) }.map(&relative)).to eq([ "app/services/imports/automation/activations.rb" ])
    expect(sources.select { |file| File.read(file).match?(/Drafts\s*\.\s*new/) }.map(&relative)).to eq([ "app/services/imports/automation/run.rb" ])
    expect(sources.select { |file| File.read(file).match?(/Maintenances\s*\.\s*new/) }.map(&relative)).to eq([ "app/services/imports/automation/run.rb" ])
    expect(sources.select { |file| File.read(file).match?(/Activations\s*\.\s*new/) }.map(&relative)).to eq([ "app/services/imports/automation/run.rb" ])
    expect(sources.select { |file| File.read(file).match?(/(?:Automation::)?Run\s*\.\s*new/) && File.read(file).include?("Automation") }.map(&relative)).to eq([ "lib/tasks/imports.rake" ])
    expect(Dir[Rails.root.join("app/jobs/**/*.rb")].push(Rails.root.join("config/recurring.yml").to_s).select { |file| File.read(file).include?("Imports::Automation") }).to be_empty

    # The job is queued by the confirmed admin action and by nothing else: no
    # other caller, no schedule.
    queuing = sources.select { |file| File.read(file).match?(/ShopPushJob\s*\.\s*(?:perform|set|new)|class:\s*ShopPushJob/) }
    expect(queuing.map(&relative)).to eq([ "app/controllers/admin/shop_controller.rb" ])
    expect(File.read(queuing.sole).scan(/ShopPushJob\s*\.\s*\w+/)).to eq([ "ShopPushJob.perform_later" ])
  end

  it "sends nothing but the documents it names, and all of them were read from the API's schema" do
    expect(Shopify::Mutations::ALL.map { |document| Shopify::Document.operations(document) }).to all(eq(%w[mutation]))
    expect(Shopify::Mutations::ALL.map { |document| document[/\b(metaobjectCreate|productSet|productUpdate|productVariantsBulkUpdate|inventorySetQuantities|metafieldsSet|translationsRegister|publishablePublish)\b/] }).to eq(
      %w[metaobjectCreate productSet productUpdate productVariantsBulkUpdate inventorySetQuantities metafieldsSet translationsRegister publishablePublish]
    )
    readings = [ Shopify::Mutations::GRANTED_SCOPES, Shopify::Mutations::ENTRY_TYPE, Shopify::Mutations::ENTRIES, Shopify::Mutations::ENTRY, Shopify::Mutations::TRANSLATABLE ]
    expect(readings.map { |document| Shopify::Document.read_only?(document) }).to all(be(true))
  end
end
