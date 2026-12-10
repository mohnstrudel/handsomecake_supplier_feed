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

  # Seal with one rule. Appending a product makes Seal add it to its group
  # in the shop, as Seal does.
  def seal_with(products: [], writes: true, name: "Partial Payments")
    listed = products.map { |id| { "product_id" => id.to_s, "variant_id" => nil } }
    rule = -> { { "id" => 4711, "name" => name, "selling_plans" => [ { "selling_plan_id" => 1 } ], "product_variants" => listed } }
    answer = ->(body) { { status: 200, body: JSON.generate(body), headers: { "Content-Type" => "application/json" } } }
    stub_request(:get, /#{Regexp.escape(seal_base)}\/subscription-rules\?page=\d+/).to_return { answer.call({ "success" => true, "payload" => { "subscription_rules" => [ rule.call.except("product_variants").merge("product_variants" => []) ] } }) }
    stub_request(:get, "#{seal_base}/subscription-rule?id=4711").to_return { answer.call({ "success" => true, "payload" => rule.call }) }
    @seal_append = stub_request(:put, "#{seal_base}/subscription-rule/append-product-variants").to_return do |request|
      JSON.parse(request.body)["product_variants"].each do |entry|
        listed << entry
        shop.join_group("gid://shopify/Product/#{entry['product_id']}", group)
      end
      answer.call({ "success" => true })
    end
    Seal::Client.new(token: "seal_test_token", allow_writes: writes)
  end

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
        "product_id" => "gid://shopify/Product/7001", "title" => title, "status" => "ACTIVE", "basis" => "title", "sku" => nil, "bases" => %w[title similar], "skus" => []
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
      expect(push.problems).to eq([ { "code" => "preview_outdated", "detail" => "A decision about the product was made after the preview: read the shop again.", "blocks" => true } ])
      expect(shopify_requests).to be_empty
    end

    it "sends nothing when the product would be written otherwise than the preview showed" do
      prepared = prepared_for
      preview = dry_run(prepared)
      prepared.variants.first.update_columns(price_eur: prepared.variants.first.price_eur + 10)

      push = confirmed(prepared, preview)

      expect(push.status).to eq("blocked")
      expect(push.problems).to include({ "code" => "preview_outdated", "detail" => "The product changed after the preview: read the shop again.", "blocks" => true })
      expect(shop.mutations).to be_empty
    end

    it "cannot rest twice on one preview: the second finds the product pushed since" do
      prepared = prepared_for
      preview = dry_run(prepared)
      confirmed(prepared, preview, seal: seal_with)
      shop.mutations.clear

      again = confirmed(prepared, preview)

      expect(again.status).to eq("blocked")
      expect(again.problems.sole["detail"]).to eq("The product was read or pushed again after this preview: use the latest one.")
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
                                   "errors" => [ { "field" => %w[input title], "message" => "Title has already been taken", "code" => "INVALID" } ] } ])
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

    it "gets its options and their names in every language when its variants differ" do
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

    it "is not created again when it is gone from the shop" do
      prepared = prepared_for
      Imports::Decisions.new(prepared, by: by).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")

      push = write(prepared)

      expect(push.status).to eq("blocked")
      expect(codes(push)).to include("shop_product_missing")
      expect(shop.mutations).to be_empty
      expect(shop.products).to be_empty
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

  # By the owner's decision there are exactly two places (AGENTS.md): the
  # task, and the job the confirmed admin action queues. Each builds both
  # clients from what Shopify::WriteConfirmation says, and nothing else.
  it "builds a writing client nowhere but in the push task and the push job, and only for a confirmed write" do
    relative = ->(file) { Pathname(file).relative_path_from(Rails.root).to_s }
    sources = Dir[Rails.root.join("{app,lib,config}/**/*.{rb,rake,erb,yml}")].reject { |file| file.end_with?("shopify/client.rb", "seal/client.rb") }
    writing = sources.select { |file| File.read(file).match?(/allow_mutations|allow_writes/) }

    expect(writing.map(&relative).sort).to eq([ "app/jobs/shop_push_job.rb", "lib/tasks/shopify.rake" ])
    writing.each do |file|
      source = File.read(file)
      expect(source.scan(/allow_(?:mutations|writes)/).size).to eq(2)
      expect(source.scan(/allow_(?:mutations|writes): (\w+)\)/).flatten).to eq(%w[confirmed confirmed])
      expect(source.scan(/^\s*confirmed = .*$/).map(&:strip)).to contain_exactly(end_with("confirmation.confirmed?"))
    end

    # The job is queued by the confirmed admin action and by nothing else: no
    # other caller, no schedule.
    queuing = sources.select { |file| File.read(file).match?(/ShopPushJob\s*\.\s*(?:perform|set|new)|class:\s*ShopPushJob/) }
    expect(queuing.map(&relative)).to eq([ "app/controllers/admin/shop_controller.rb" ])
    expect(File.read(queuing.sole).scan(/ShopPushJob\s*\.\s*\w+/)).to eq([ "ShopPushJob.perform_later" ])
  end

  it "sends nothing but the documents it names, and all of them were read from the API's schema" do
    expect(Shopify::Mutations::ALL.map { |document| Shopify::Document.operations(document) }).to all(eq(%w[mutation]))
    expect(Shopify::Mutations::ALL.map { |document| document[/\b(metaobjectCreate|productSet|productUpdate|productVariantsBulkUpdate|metafieldsSet|translationsRegister|publishablePublish)\b/] }).to eq(
      %w[metaobjectCreate productSet productUpdate productVariantsBulkUpdate metafieldsSet translationsRegister publishablePublish]
    )
    expect([ Shopify::Mutations::GRANTED_SCOPES, Shopify::Mutations::ENTRY_TYPE, Shopify::Mutations::TRANSLATABLE ].map { |document| Shopify::Document.read_only?(document) }).to all(be(true))
  end
end
