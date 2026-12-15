require "rails_helper"
require "rake"

# The tasks that read the shop's references, print what a prepared product
# would be in the shop and link products the shop already has.
RSpec.describe "rake shopify:references, shopify:plan and shopify:link" do
  include ShopifyHelpers

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:supplier) { create(:fnc_supplier) }

  def invoke(task, env = {})
    Rake::Task[task].reenable
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  def ready_product
    seed_ai_prices
    store_rate
    stub_openai_pipeline
    listing = supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio", scale: "1:6")
    prepare(listing).prepared
  end

  def in_directory
    Dir.mktmpdir do |directory|
      stub_const("Shopify::PlanReport::DIRECTORY", Pathname(directory))
      yield directory
    end
  end

  describe "shopify:references" do
    it "sends nothing when the shop is not configured" do
      expect { invoke("shopify:references") }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "reads the shop, takes its franchises in and says what it found" do
      prepared = ready_product
      stub_shop_references

      output = invoke("shopify:references", configured)

      expect(output).to include("nothing was changed in the shop", "entry: vendor_manufacturer", "publication", "Franchises of the shop in the directory: 3 linked, of these 2 new.", "Prepared products looked at again: 1")
      expect(prepared.reload.state).to eq("ready")
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    # Owner, 2026-12-11 (#58).
    it "says which of Shopify's categories a new product gets, and why none where it found none" do
      stub_shop_references

      expect(invoke("shopify:references", configured)).to include(
        "Shopify's standard category of a new product: Arts & Entertainment > Hobbies & Creative Arts > Collectibles (gid://shopify/TaxonomyCategory/ae-2-2)."
      )

      stub_shop_references("ReferenceStandardCategory" => shopify_ok({ "taxonomy" => { "categories" => page([]) } }))
      output = invoke("shopify:references", configured)

      expect(output).to include(
        "Shopify's taxonomy has no category with the full name \"Arts & Entertainment > Hobbies & Creative Arts > Collectibles\" " \
        "(the references read at #{ShopReference.minimum(:read_at).utc.iso8601}, searched for \"Collectibles\"): a new product is created with this category or not at all."
      )
      expect(output).not_to include("Shopify's standard category of a new product:")
    end

    it "leaves what was stored when the shop cannot be read" do
      stub_shop_references("ReferenceLocations" => shopify_denied("locations", "read_locations"))

      expect { invoke("shopify:references", configured) }.to raise_error(SystemExit).and output(/were not read, and what was stored is unchanged: Access denied/).to_stderr
      expect(ShopReference.count).to eq(0)
    end
  end

  describe "shopify:plan" do
    it "says so when no product is ready" do
      expect { invoke("shopify:plan") }.to raise_error(SystemExit).and output(/No prepared product was found that is ready/).to_stderr
    end

    it "prints the plan of every ready product, asks the shop for existing ones and writes the plans to a file" do
      prepared = ready_product
      read_shop_references
      shopify_requests.clear

      in_directory do |directory|
        output = invoke("shopify:plan", configured)

        expect(output).to include(
          "Prepared product #{prepared.id} (supplier product #{prepared.supplier_product.id}): ready for the shop as a draft",
          "Title:        Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio", "dragon-studio-messmer", "stock 2 at Main Warehouse",
          "hsmc_meta.franchise            Elden Ring", "Translation de: Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio",
          "Sales channels (2): Online Store, Shop", "Selling plan: Partial Payments (of Seal Subscriptions, assigned through Seal's API)",
          "1 of 1 could be created as drafts. In the shop already: 0, of these lacking something: 0. Nothing was written: a plan only reads (bin/rails shopify:push brings a product into the shop).", "The shop was asked for existing products."
        )
        expect(output).not_to include("shopify:link")
        file = JSON.parse(File.read(File.join(directory, Dir.children(directory).sole)))
        expect(file).to include("read_only" => true)
        expect(file["plans"].sole).to include(
          "prepared_id" => prepared.id, "action" => "create", "completion" => nil, "stock_location" => { "id" => "gid://shopify/Location/11", "name" => "Main Warehouse" }
        )
      end
      expect(shopify_operations.uniq).to eq(%w[ExistingVariants ExistingProducts])
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    # Owner, 2026-12-11 (#58).
    it "prints Shopify's standard category of a new product under its type" do
      ready_product
      read_shop_references

      in_directory do
        expect(invoke("shopify:plan", configured)).to include(
          "  Type:         Collectibles > Video Games > Figurines   tags: SMM",
          "  Category:     Arts & Entertainment > Hobbies & Creative Arts > Collectibles (Shopify's standard category)"
        )
      end
    end

    it "says what stands in the way" do
      ready_product
      read_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => { "nodes" => [
        { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer", "product" => { "id" => "gid://shopify/Product/7", "title" => "Old Messmer", "status" => "DRAFT" } }
      ] } }))

      in_directory do
        output = invoke("shopify:plan", configured)

        expect(output).to include(
          "NOT ready for the shop", "Stands in the way:", "sku_in_shop: The shop already has the SKU dragon-studio-messmer: \"Old Messmer\" (draft, gid://shopify/Product/7).",
          "0 of 1 could be created", "A product the shop already has is completed once it is linked: bin/rails shopify:link."
        )
      end
    end

    it "reads a linked product's state and says what it lacks and what is left as it is" do
      prepared = ready_product
      read_shop_references
      Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, title: "Messmer", basis: "title")
      product = shop_product(variants: [ shop_variant("price" => "500.00") ], title: "Elden Ring - Messmer | Resin Statue | by Dragon Studio")
      stub_shop_references(shop_product_answers(product, { "de" => { "title" => "Titel", "body_html" => "<p>Text</p>" }, "fr" => { "title" => "Titre", "body_html" => "<p>Texte</p>" } }))
      shopify_requests.clear

      in_directory do |directory|
        output = invoke("shopify:plan", configured)

        expect(output).to include(
          "Prepared product #{prepared.id} (supplier product #{prepared.supplier_product.id}): the shop has it; ",
          "In the shop:  #{ShopifyHelpers::SHOP_PRODUCT_ID} \"Elden Ring - Messmer | Resin Statue | by Dragon Studio\" (active), the shop had it (recognised by: title)",
          "variant.sku                    dragon-studio-messmer", "metafield.franchise            Elden Ring", "publication                    Shop",
          "selling_plan                   Partial Payments (through Seal's API)", "Left as the shop has it (3):",
          "variant.price                  shop: 500.00", "0 of 1 could be created as drafts. In the shop already: 1, of these lacking something: 1."
        )
        expect(output).not_to include("Title:        Elden Ring")
        completion = JSON.parse(File.read(File.join(directory, Dir.children(directory).sole)))["plans"].sole
        expect(completion).to include("action" => "complete")
        expect(completion["completion"]).to include("shop_product_id" => ShopifyHelpers::SHOP_PRODUCT_ID, "variants" => { prepared.variants.first.variant_key => "gid://shopify/ProductVariant/7201" })
      end
      expect(shopify_operations.uniq).to eq(%w[ExistingVariants ExistingProducts ProductState ProductStateMedia ProductStateTranslations])
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "does not create a linked product again that the shop no longer has" do
      prepared = ready_product
      read_shop_references
      Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, title: "Messmer", basis: "title")

      in_directory do
        output = invoke("shopify:plan", configured)

        expect(output).to include("NOT ready for the shop", "shop_product_missing: The shop no longer has #{ShopifyHelpers::SHOP_PRODUCT_ID}. It is not created again", "0 of 1 could be created as drafts. In the shop already: 0,")
      end
    end

    it "does not ask the shop with CHECK=no, and not without credentials" do
      prepared = ready_product
      read_shop_references
      shopify_requests.clear

      in_directory do
        expect(invoke("shopify:plan", configured.merge("CHECK" => "no", "PRODUCTS" => prepared.supplier_product.id.to_s))).to include("The shop was not asked for existing products.")
        expect(invoke("shopify:plan")).to include("The shop was not asked")

        Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, title: "Messmer")
        expect(invoke("shopify:plan")).to include("the shop has it; what it lacks was not looked at", "In the shop:  #{ShopifyHelpers::SHOP_PRODUCT_ID} \"Messmer\", the shop had it (recognised by: manual)")
      end
      expect(shopify_requests).to be_empty
    end
  end

  describe "shopify:link" do
    let(:title) { "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" }
    let(:same) { { "id" => "gid://shopify/Product/7", "title" => title, "status" => "ACTIVE" } }
    let(:similar) { { "id" => "gid://shopify/Product/8", "title" => "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", "status" => "DRAFT" } }

    # A shop that has the product under its title and a second one that names the character.
    def shop_with_both(one: nil)
      stub_shop_references(
        "ExistingProducts" => ->(variables) { shopify_ok({ "products" => { "nodes" => variables["query"].start_with?("title:") ? [ same ] : [ same, similar ] } }) },
        "ExistingProduct" => shopify_ok({ "product" => one })
      )
      shopify_requests.clear
    end

    def linked_product
      prepared = ready_product
      read_shop_references
      prepared
    end

    it "sends nothing when the shop is not configured" do
      expect { invoke("shopify:link") }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "shows what the shop has and links nothing unasked" do
      prepared = linked_product
      shop_with_both

      output = invoke("shopify:link", configured)

      expect(output).to include(
        "Prepared product #{prepared.id} (supplier product #{prepared.supplier_product.id}): #{title}",
        "title    gid://shopify/Product/7 (active) \"#{title}\": certain",
        "similar  gid://shopify/Product/8 (draft) \"Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio\": for a person to decide",
        "1 of 1 have exactly one product in the shop with the whole title.", "Nothing was linked. Link them with CONFIRM=yes BY=<your name>."
      )
      expect(ShopProduct.count).to eq(0)
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "links what is certain when asked to, under a name, and leaves the shop as it is" do
      prepared = linked_product
      shop_with_both

      expect { invoke("shopify:link", configured.merge("CONFIRM" => "yes")) }.to raise_error(SystemExit).and output(/needs a name: BY=<your name>/).to_stderr
      expect(ShopProduct.count).to eq(0)

      expect(invoke("shopify:link", configured.merge("CONFIRM" => "yes", "BY" => "Anton"))).to include("1 were linked. The shop was not changed.")
      expect(prepared.reload.shop_product).to have_attributes(shopify_product_id: "gid://shopify/Product/7", basis: "title", linked_by: "Anton")
      expect(prepared.decisions.sole.action).to eq("link_shop_product")
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])

      expect { invoke("shopify:link", configured) }.to raise_error(SystemExit).and output(/No prepared product without a link was found/).to_stderr
    end

    it "links one product by a person's word, and takes the link back" do
      prepared = linked_product
      shop_with_both(one: similar)
      product = { "PRODUCT" => prepared.supplier_product.id.to_s }

      expect { invoke("shopify:link", configured.merge(product, "SHOP_PRODUCT" => "8")) }.to raise_error(SystemExit).and output(/needs a name/).to_stderr
      expect { invoke("shopify:link", configured.merge("SHOP_PRODUCT" => "8", "BY" => "Anton")) }.to raise_error(SystemExit).and output(/Name exactly one product/).to_stderr

      output = invoke("shopify:link", configured.merge(product, "SHOP_PRODUCT" => "8", "BY" => "Anton"))
      expect(output).to include("Prepared product #{prepared.id} is now linked to gid://shopify/Product/8 \"Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio\".")
      expect(prepared.reload.shop_product).to have_attributes(basis: "similar", linked_by: "Anton")

      expect(invoke("shopify:link", configured.merge(product, "UNLINK" => "yes", "BY" => "Anton"))).to include("is no longer linked")
      expect(prepared.reload.shop_product).to be_nil
      expect(prepared.decisions.order(:id).map(&:action)).to eq(%w[link_shop_product unlink_shop_product])
    end

    it "does not link to a product the shop does not have" do
      prepared = linked_product
      shop_with_both(one: nil)

      expect { invoke("shopify:link", configured.merge("PRODUCT" => prepared.supplier_product.id.to_s, "SHOP_PRODUCT" => "9", "BY" => "Anton")) }
        .to raise_error(SystemExit).and output(/Not linked: The shop has no product gid:\/\/shopify\/Product\/9\./).to_stderr
      expect(ShopProduct.count).to eq(0)
    end

    it "says by a person's word that a product of the shop is another statue, and takes that back" do
      prepared = linked_product
      shop_with_both
      named = { "PRODUCT" => prepared.supplier_product.id.to_s, "SHOP_PRODUCT" => "8" }

      expect { invoke("shopify:link", configured.merge(named, "ANOTHER_STATUE" => "maybe", "BY" => "Anton")) }.to raise_error(SystemExit).and output(/ANOTHER_STATUE is yes or undo/).to_stderr
      expect { invoke("shopify:link", configured.merge("ANOTHER_STATUE" => "yes", "BY" => "Anton")) }.to raise_error(SystemExit).and output(/Name the shop's product: SHOP_PRODUCT=/).to_stderr
      expect { invoke("shopify:link", configured.merge(named, "ANOTHER_STATUE" => "yes")) }.to raise_error(SystemExit).and output(/Another statue is a decision and needs a name/).to_stderr
      expect(OtherStatue.count).to eq(0)

      output = invoke("shopify:link", configured.merge(named, "ANOTHER_STATUE" => "yes", "BY" => "Anton"))
      expect(output).to include("Prepared product #{prepared.id}: gid://shopify/Product/8 \"#{similar['title']}\" is now said to be another statue. That the shop has it no longer stands in the way.")
      expect(output).not_to include("numbered")
      expect(prepared.reload.other_statues.sole).to have_attributes(basis: "similar", decided_by: "Anton", skus: [])
      expect(prepared.shop_product).to be_nil

      expect(invoke("shopify:link", configured)).to include(
        "similar  gid://shopify/Product/8 (draft) \"#{similar['title']}\": said to be another statue", "title    gid://shopify/Product/7 (active) \"#{title}\": certain"
      )

      expect(invoke("shopify:link", configured.merge(named, "ANOTHER_STATUE" => "undo", "BY" => "Anton"))).to include("gid://shopify/Product/8 is no longer said to be another statue.")
      expect(prepared.reload.other_statues).to be_empty
      expect(prepared.decisions.order(:id).map(&:action)).to eq(%w[declare_other_statue withdraw_other_statue])
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    end

    it "says when the shop's product has the SKU, and how the product gets a numbered one" do
      prepared = linked_product
      stub_shop_references("ExistingVariants" => shopify_ok({ "productVariants" => { "nodes" => [
        { "id" => "gid://shopify/ProductVariant/1", "sku" => "dragon-studio-messmer", "product" => { "id" => "gid://shopify/Product/5", "title" => "Old Messmer", "status" => "DRAFT" } }
      ] } }))
      id = prepared.supplier_product.id

      output = invoke("shopify:link", configured.merge("PRODUCT" => id.to_s, "SHOP_PRODUCT" => "5", "ANOTHER_STATUE" => "yes", "BY" => "Anton"))

      expect(output).to include("It has the SKU dragon-studio-messmer: the product gets a numbered one when it is prepared again (bin/rails imports:prepare PRODUCTS=#{id}).")
      expect(prepared.reload.other_statues.sole).to have_attributes(basis: "sku", skus: %w[dragon-studio-messmer])
    end

    it "does not say it of a product the shop does not find for this one" do
      prepared = linked_product
      shop_with_both

      expect { invoke("shopify:link", configured.merge("PRODUCT" => prepared.supplier_product.id.to_s, "SHOP_PRODUCT" => "9", "ANOTHER_STATUE" => "yes", "BY" => "Anton")) }
        .to raise_error(SystemExit).and output(/Nothing was decided: The shop finds no product gid:\/\/shopify\/Product\/9 for this one/).to_stderr
      expect(OtherStatue.count).to eq(0)
    end
  end

  describe "shopify:push" do
    def in_push_directory
      Dir.mktmpdir do |directory|
        stub_const("Shopify::PushReport::DIRECTORY", Pathname(directory))
        yield directory
      end
    end

    # A ready product and a shop that can be written to, with its references read.
    def pushable
      prepared = ready_product
      shop = WritableShop.new(self)
      Shopify::ReferenceSync.call(client: shopify_client)
      shopify_requests.clear
      [ prepared, shop ]
    end

    it "sends nothing when the shop is not configured" do
      expect { invoke("shopify:push") }.to raise_error(SystemExit).and output(/Shopify is not configured\. Nothing was sent\./).to_stderr
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "is a dry run unless it is told otherwise: it prints what would be sent, writes it to a file and sends queries only" do
      prepared, shop = pushable

      in_push_directory do |directory|
        output = invoke("shopify:push", configured)

        expect(output).to include(
          "Prepared product #{prepared.id} (supplier product #{prepared.supplier_product.id}): DRY RUN, nothing was sent (create)",
          "planned  create_product  CreateProduct: \"Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio\" as DRAFT; dragon-studio-messmer",
          "stock 2", "planned  translations    RegisterTranslations: de.title, de.body_html, fr.title, fr.body_html", "planned  sales_channels  Publish: 2 channels",
          "skipped  selling_plan", "Seal is not configured (SEAL_API_TOKEN)", "1 planned",
          "This was a dry run: nothing was changed in the shop. A write needs WRITE=yes CONFIRM=#{ShopifyHelpers::SHOP} BY=<your name> PRODUCTS=<IDs>."
        )
        file = JSON.parse(File.read(File.join(directory, Dir.children(directory).sole)))
        expect(file["pushes"].sole).to include("dry_run" => true, "status" => "planned", "started_by" => "dry run")
        expect(file["pushes"].sole["steps"].first.dig("variables", "input", "status")).to eq("DRAFT")
      end
      expect(shop.mutations).to be_empty
      expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
      expect(ShopPush.sole).to have_attributes(dry_run: true, status: "planned")
    end

    it "writes only when it is told who, which products and which shop" do
      prepared, shop = pushable
      product = { "PRODUCTS" => prepared.supplier_product.id.to_s }
      write = configured.merge("WRITE" => "yes")

      expect { invoke("shopify:push", write.merge(product, "CONFIRM" => ShopifyHelpers::SHOP)) }.to raise_error(SystemExit).and output(/A write needs a name/).to_stderr
      expect { invoke("shopify:push", write.merge("BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP)) }.to raise_error(SystemExit).and output(/A write names its products/).to_stderr
      expect { invoke("shopify:push", write.merge(product, "BY" => "Anton")) }.to raise_error(SystemExit).and output(/confirmed with the shop's domain: CONFIRM=#{ShopifyHelpers::SHOP}\. Nothing was sent\./).to_stderr
      expect { invoke("shopify:push", write.merge(product, "BY" => "Anton", "CONFIRM" => "another-shop.myshopify.com")) }.to raise_error(SystemExit).and output(/Nothing was sent/).to_stderr
      expect(shop.mutations).to be_empty
      expect(shopify_requests).to be_empty
      expect(ShopPush.count).to eq(0)
    end

    # #28: the scheduled run's name carries the scheduled run's writes.
    it "takes no push, a dry run or a write, under the scheduled run's name" do
      prepared, shop = pushable
      product = { "PRODUCTS" => prepared.supplier_product.id.to_s }

      [ configured.merge("BY" => Imports::Automation::BY), configured.merge(product, "WRITE" => "yes", "BY" => " Scheduled RUN ", "CONFIRM" => ShopifyHelpers::SHOP) ].each do |env|
        expect { invoke("shopify:push", env) }.to raise_error(SystemExit).and output(/BY names the scheduled run, which no person pushes under: BY=<your name>\. Nothing was sent\./).to_stderr
      end
      expect(shop.mutations).to be_empty
      expect(shopify_requests).to be_empty
      expect(ShopPush.count).to eq(0)
      # An administrator's address is never the name (ShopPushJob takes requested_by, the session's e-mail address).
      admin = AdminUser.new(email: Imports::Automation::BY, password: "a long enough password")
      expect(admin).not_to be_valid
      expect(admin.errors[:email]).to be_present
    end

    # Owner, 2026-12-11.
    it "reads the shop's references again before a write where they are too old: by queries, and it says so" do
      prepared, shop = pushable
      ShopReference.update_all(read_at: 30.hours.ago)
      before = ShopReference.minimum(:read_at).utc.iso8601

      in_push_directory do
        output = invoke("shopify:push", configured.merge("WRITE" => "yes", "PRODUCTS" => prepared.supplier_product.id.to_s, "BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP))

        expect(output).to include(
          "written, and the shop's product still lacks something (create #{shop.product['id']})",
          "ok       references      shop: references: read again at #{ShopReference.minimum(:read_at).utc.iso8601}, 34 rows " \
          "(entry 15, locale 4, location 1, metafield_definition 10, publication 2, selling_plan_group 1, taxonomy_category 1); the reading before: #{before}"
        )
        expect(output).not_to include("references_outdated")
      end
      readings = shopify_requests.select { |body| Shopify::Document.name(body["query"]).start_with?("Reference") }
      expect(readings.flat_map { |body| Shopify::Document.operations(body["query"]) }.uniq).to eq(%w[query])
      expect(shop.mutations.map(&:first).first).to eq("CreateProduct")
    end

    it "creates the draft when all three are said, and says so" do
      prepared, shop = pushable

      in_push_directory do
        output = invoke("shopify:push", configured.merge("WRITE" => "yes", "PRODUCTS" => prepared.supplier_product.id.to_s, "BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP))

        expect(output).to include("written, and the shop's product still lacks something (create #{shop.product['id']})", "ok       create_product", "1 incomplete", "This was a WRITE to #{ShopifyHelpers::SHOP}.")
      end
      expect(shop.product).to include("status" => "DRAFT", "title" => "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      expect(prepared.reload.shop_product).to have_attributes(origin: "created", linked_by: "Anton")
    end

    it "replaces a SKU the import wrote itself only with REPLACE_OWN_SKUS=yes" do
      prepared, shop = pushable
      write = configured.merge("WRITE" => "yes", "PRODUCTS" => prepared.supplier_product.id.to_s, "BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP)

      in_push_directory do
        invoke("shopify:push", write)
        variant = prepared.variants.sole
        variant.correct(sku: "dragon-studio-messmer-2.0")
        variant.save!

        invoke("shopify:push", write)
        expect(shop.product["variants"]["nodes"].sole["sku"]).to eq("dragon-studio-messmer")

        output = invoke("shopify:push", write.merge("REPLACE_OWN_SKUS" => "yes"))
        expect(output).to include("ok       variants        UpdateVariants: sku dragon-studio-messmer-2.0", "own_sku_replaced: The SKU dragon-studio-messmer was written by the import")
        expect(shop.product["variants"]["nodes"].sole["sku"]).to eq("dragon-studio-messmer-2.0")
      end
    end

    # Owner, 2026-12-10.
    it "activates a draft the import created only with ACTIVATE=yes, in a run that does nothing else" do
      prepared, shop = pushable
      product = { "PRODUCTS" => prepared.supplier_product.id.to_s }
      write = configured.merge(product, "WRITE" => "yes", "BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP)

      in_push_directory do
        invoke("shopify:push", write)
        id = shop.product["id"]

        # Seal is not configured here: the draft lacks the instalment plan.
        output = invoke("shopify:push", write.merge("ACTIVATE" => "yes"))
        expect(output).to include("NOT sent: something stands in the way (activate #{id})", "draft_incomplete: The draft still lacks selling_plan: push it first.")
        expect(shop.product["status"]).to eq("DRAFT")

        shop.join_group(id, { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
        shop.mutations.clear
        # A push that was not told to activate never does.
        expect(invoke("shopify:push", write)).to include("written and read back: nothing is missing (complete #{id})")
        expect(shop.product["status"]).to eq("DRAFT")

        output = invoke("shopify:push", configured.merge(product, "ACTIVATE" => "yes"))
        expect(output).to include(
          "DRY RUN, nothing was sent (activate #{id})", "planned  activate        UpdateProduct: status ACTIVE: the draft becomes visible to customers",
          "A write needs WRITE=yes CONFIRM=#{ShopifyHelpers::SHOP} BY=<your name> PRODUCTS=<IDs> ACTIVATE=yes."
        )
        expect(shop.mutations).to be_empty

        output = invoke("shopify:push", write.merge("ACTIVATE" => "yes"))
        expect(output).to include("activated and read back: the shop's product is active (activate #{id})", "ok       activate", "This was a WRITE to #{ShopifyHelpers::SHOP}.")
        expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => id, "status" => "ACTIVE" } } ] ])
        expect(shop.product["status"]).to eq("ACTIVE")

        shop.mutations.clear
        expect(invoke("shopify:push", write.merge("ACTIVATE" => "yes"))).to include("nothing was sent: the shop's product is active already (activate #{id})")
        expect(invoke("shopify:push", configured.merge(product, "ACTIVATE" => "yes"))).to include("DRY RUN, nothing was sent: there is nothing to activate (activate #{id})")
        expect { invoke("shopify:push", write.merge("ACTIVATE" => "yes", "REPLACE_OWN_SKUS" => "yes")) }.to raise_error(SystemExit).and output(/not both/).to_stderr
        expect(shop.mutations).to be_empty
      end
    end

    # Owner, 2026-12-08 and 2026-12-10.
    it "keeps the stock only with MAINTAIN=yes, in a run that does nothing else" do
      prepared, shop = pushable
      product = { "PRODUCTS" => prepared.supplier_product.id.to_s }
      write = configured.merge(product, "WRITE" => "yes", "BY" => "Anton", "CONFIRM" => ShopifyHelpers::SHOP)

      in_push_directory do
        invoke("shopify:push", write)
        id = shop.product["id"]
        shop.sell("dragon-studio-messmer", 2)
        prepared.supplier_product.update_columns(last_scraped_at: Time.current)
        shop.mutations.clear

        # Without PRODUCTS, a dry run looks at every product the shop has.
        output = invoke("shopify:push", configured.merge("MAINTAIN" => "yes"))
        expect(output).to include(
          "DRY RUN, nothing was sent (maintain #{id})", "planned  stock           SetStock: dragon-studio-messmer: 0 -> 2 (refill)",
          "A write needs WRITE=yes CONFIRM=#{ShopifyHelpers::SHOP} BY=<your name> PRODUCTS=<IDs> MAINTAIN=yes."
        )
        expect(shop.mutations).to be_empty

        output = invoke("shopify:push", write.merge("MAINTAIN" => "yes"))
        expect(output).to include("written and read back: the shop has what the run wrote (maintain #{id})", "ok       stock", "This was a WRITE to #{ShopifyHelpers::SHOP}.")
        expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
        expect(shop.stock_of("dragon-studio-messmer")).to eq(2)

        shop.mutations.clear
        expect(invoke("shopify:push", configured.merge(product, "MAINTAIN" => "yes"))).to include("DRY RUN, nothing was sent: the stock is what the stock rule wants, and nothing else is due (maintain #{id})")
        expect { invoke("shopify:push", write.merge("MAINTAIN" => "yes", "ACTIVATE" => "yes")) }.to raise_error(SystemExit).and output(/MAINTAIN=yes alone/).to_stderr
        expect { invoke("shopify:push", write.merge("MAINTAIN" => "yes", "REPLACE_OWN_SKUS" => "yes")) }.to raise_error(SystemExit).and output(/MAINTAIN=yes alone/).to_stderr
        expect(shop.mutations).to be_empty
      end
    end
  end
end
