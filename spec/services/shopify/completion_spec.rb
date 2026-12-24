require "rails_helper"

# What a product the shop already has still lacks of its plan: gaps are
# filled, and nothing the shop has is replaced.
RSpec.describe Shopify::Completion do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:sku) { "dragon-studio-messmer" }
  let(:group) { { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } }
  let(:german) { { "title" => "Elden Ring - Messmer | 1:6 Resin-Statue | von Dragon Studio", "body_html" => "<p>Der Text des Shops.</p>" } }
  let(:french) { { "title" => "Elden Ring - Messmer | Statue en résine 1:6 | par Dragon Studio", "body_html" => "<p>Le texte de la boutique.</p>" } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  # A prepared product that is linked to the shop's product, and its plan.
  # The shop's entries are read first: a variant's edition is the shop's (#73).
  def linked_plan(**changes)
    read_shop_references
    prepared = prepare(supplier_listing(**attributes, **changes)).prepared
    Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
    Shopify::ProductPlan.call(prepared.reload)
  end

  def state_of(product, translations = { "de" => german, "fr" => french }, locales: %w[de fr])
    stub_shop_references(shop_product_answers(product, translations))
    Shopify::ProductState.read(ShopifyHelpers::SHOP_PRODUCT_ID, locales: locales, client: shopify_client)
  end

  # The plan's metafields as the shop would hold them.
  def stored(plan, except: [], **changes)
    plan.metafields.reject { |field| except.include?(field["key"]) }.map do |field|
      value = changes.fetch(field["key"].to_sym) { field["value"].is_a?(Array) ? JSON.generate(field["value"]) : field["value"] }
      { "key" => field["key"], "type" => field["type"], "value" => value }
    end
  end

  # A product of the shop that has everything the plan says.
  def complete_product(plan, **changes)
    variant = plan.variants.first
    defaults = {
      variants: [ shop_variant("sku" => variant["sku"], "price" => variant["price"], "inventoryItem" => { "id" => "gid://shopify/InventoryItem/7301", "tracked" => true, "unitCost" => { "amount" => variant["cost"] } }) ],
      metafields: stored(plan), groups: [ group ], channels: plan.publications.map { |channel| channel["id"] }
    }
    shop_product(**defaults.merge(changes))
  end

  def added(completion) = completion.additions.map { |addition| [ addition.field, addition.shows ] }
  def kept(completion) = completion.kept.map { |entry| [ entry.field, entry.shop, entry.plan ] }

  it "adds nothing to a product that has everything" do
    plan = linked_plan
    completion = described_class.call(plan, state_of(complete_product(plan)))

    expect(completion).to have_attributes(shop_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, status: "ACTIVE", additions: [], kept: [], problems: [])
    expect(completion).to be_nothing_missing
    expect(completion).not_to be_blocked
    expect(completion.variants).to eq(plan.variants.first["key"] => "gid://shopify/ProductVariant/7201")
  end

  it "adds what the product lacks: the SKU, a metafield, a sales channel, the instalment plan, a language" do
    plan = linked_plan
    product = complete_product(
      plan, variants: [ shop_variant("price" => plan.variants.first["price"], "inventoryItem" => { "id" => "gid://shopify/InventoryItem/7301", "tracked" => true, "unitCost" => nil }) ],
            metafields: stored(plan, except: %w[scale]), groups: [], channels: [ "gid://shopify/Publication/21" ]
    )
    completion = described_class.call(plan, state_of(product, { "de" => german, "fr" => {} }))

    expect(added(completion)).to eq([
      [ "variant.sku", sku ],
      [ "variant.cost", "#{plan.variants.first['cost']} EUR" ],
      [ "metafield.scale", "1:6" ],
      [ "translation.fr.title", "Elden Ring - Messmer | Statue en résine 1:6 | par Dragon Studio" ],
      [ "translation.fr.body_html", "#{plan.translations.last['descriptionHtml'].size} characters, the prepared text" ],
      [ "publication", "Shop" ],
      [ "selling_plan", "Partial Payments (through Seal's API)" ]
    ])
    expect(completion.additions.map { |addition| [ addition.field, addition.target ] }.first(3)).to eq([
      [ "variant.sku", "gid://shopify/ProductVariant/7201" ], [ "variant.cost", "gid://shopify/ProductVariant/7201" ], [ "metafield.scale", ShopifyHelpers::SHOP_PRODUCT_ID ]
    ])
    expect(completion.additions.third.value).to eq("namespace" => "hsmc_meta", "key" => "scale", "type" => "list.metaobject_reference", "value" => [ "gid://shopify/Metaobject/301" ])
    expect(completion.additions.last.value).to eq(group.merge("via" => "seal"))
    expect(completion.kept).to be_empty
  end

  it "leaves what the shop has, also where the plan says something else, and says where they differ" do
    plan = linked_plan
    product = complete_product(
      plan, title: "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", productType: "Toys & Hobbies > Action Figures",
            variants: [ shop_variant("sku" => "dragon-messmer", "price" => "500.00") ],
            metafields: stored(plan, edition_size: "99", scale: "[\"gid://shopify/Metaobject/302\"]")
    )
    completion = described_class.call(plan, state_of(product))

    expect(completion.additions).to be_empty
    expect(kept(completion)).to eq([
      [ "product.productType", "Toys & Hobbies > Action Figures", "Collectibles > Video Games > Figurines" ],
      [ "product.title", "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio", "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio" ],
      [ "variant.sku", "dragon-messmer", sku ],
      [ "variant.cost", "322.52", plan.variants.first["cost"] ],
      [ "variant.price", "500.00", plan.variants.first["price"] ],
      [ "metafield.scale", "1:4", "1:6" ],
      [ "metafield.edition_size", "99", "199" ]
    ])
  end

  # The owner, 2026-12-09: the one value of the shop that may give way.
  it "replaces a SKU that is named as the import's own, and no other" do
    plan = linked_plan
    product = complete_product(plan, variants: [ shop_variant("sku" => "Dragon-Studio-Messmer-Regular-1-to-6", "price" => plan.variants.first["price"]) ])

    kept = described_class.call(plan, state_of(product))
    replaced = described_class.call(plan, state_of(product), own_skus: [ "dragon-studio-messmer-regular-1-to-6" ])
    foreign = described_class.call(plan, state_of(product), own_skus: [ "something-else" ])

    expect(kept.kept.map(&:field)).to include("variant.sku")
    expect(kept.additions).to be_empty
    expect(replaced.additions.map { |addition| [ addition.field, addition.target, addition.value ] }).to eq([ [ "variant.sku", "gid://shopify/ProductVariant/7201", sku ] ])
    expect(replaced.kept.map(&:field)).not_to include("variant.sku")
    expect(replaced.problems.map { |problem| [ problem.code, problem.blocks ] }).to eq([ [ "own_sku_replaced", false ] ])
    expect(foreign.additions).to be_empty
    expect(foreign.kept.map(&:field)).to include("variant.sku")
  end

  it "does not count another spelling as another value" do
    plan = linked_plan(variants: [ { full_price: BigDecimal("609.00"), dimensions: { "height" => 30, "width" => 19, "unit" => "cm" } } ])
    product = complete_product(plan, vendor: "DRAGON Studio", metafields: stored(plan, dimensions: "H30 W19 CM;"))

    expect(plan.metafields.find { |field| field["key"] == "dimensions" }["value"]).to eq("H30 W19 cm")
    expect(described_class.call(plan, state_of(product))).to have_attributes(additions: [], kept: [])
  end

  # The owner, 2026-12-09: a scale nobody states is left out, and a SKU names no scale that tells nothing apart.
  it "adds the SKU of a product without a scale, and no scale" do
    plan = linked_plan(scale: nil, original_title: "Elden Ring Messmer the Impaler Statue", variants: [ { full_price: BigDecimal("609.00"), dimensions: { "height" => 30, "unit" => "cm" } } ])
    expect(plan.metafields.map { |field| field["key"] }).not_to include("scale")
    product = complete_product(plan, variants: [ shop_variant("sku" => nil) ], metafields: stored(plan, except: %w[edition]))

    completion = described_class.call(plan, state_of(product))

    expect(completion.additions.map { |addition| [ addition.field, addition.shows ] }).to eq([ [ "variant.sku", "dragon-studio-messmer" ], [ "metafield.edition", "Regular" ] ])
    expect(completion.problems).to be_empty
  end

  it "does not add a release date that only stands in for one the supplier did not name" do
    plan = linked_plan(release_date: nil, release_date_precision: nil)
    date = plan.metafields.find { |field| field["key"] == "release_date" }
    expect(date).to include("value" => (FeedSettings.business_day >> 12).iso8601, "assumed" => true)

    completion = described_class.call(plan, state_of(complete_product(plan, metafields: stored(plan, except: %w[release_date]))))

    expect(completion.additions).to be_empty
    expect(completion.problems.map { |problem| [ problem.code, problem.blocks, problem.detail ] }).to eq([
      [ "assumption_not_added", false, "The release date #{date['value']} is an assumption: it is not added to a product the shop already has." ]
    ])
  end

  it "adds a release date the supplier named" do
    plan = linked_plan
    expect(plan.metafields.find { |field| field["key"] == "release_date" }).not_to have_key("assumed")

    completion = described_class.call(plan, state_of(complete_product(plan, metafields: stored(plan, except: %w[release_date]))))

    expect(completion.additions.map { |addition| [ addition.field, addition.shows ] }).to eq([ [ "metafield.release_date", "2027-09-30" ] ])
  end

  it "never touches title, status, tags, template, price or stock, whatever they are" do
    plan = linked_plan
    product = complete_product(plan, status: "ARCHIVED", tags: [], templateSuffix: nil, variants: [ shop_variant("sku" => sku, "price" => "0.00", "inventoryPolicy" => "CONTINUE") ])
    completion = described_class.call(plan, state_of(product))

    expect(completion.additions).to be_empty
    expect(kept(completion)).to include([ "product.template", "(none)", "free-shipping-product" ], [ "product.tags", "(none)", "SMM" ], [ "variant.price", "0.00", plan.variants.first["price"] ])
    expect(completion.status).to eq("ARCHIVED")
  end

  it "fills an empty description, vendor and product type" do
    plan = linked_plan
    completion = described_class.call(plan, state_of(complete_product(plan, descriptionHtml: "<p> </p>", vendor: "", productType: nil)))

    expect(added(completion)).to eq([
      [ "product.descriptionHtml", "#{plan.product['descriptionHtml'].size} characters" ], [ "product.vendor", "Dragon Studio" ],
      [ "product.productType", "Collectibles > Video Games > Figurines" ]
    ])
  end

  # #117, part 1: the lines of the letters reach a new product with its
  # description. A description the shop has is the shop's, in every language.
  describe "a product whose variants hold a letter" do
    def lettered_plan
      read_shop_references
      store_shop_values(editions: %w[A B])
      prepared = prepare(supplier_listing(**attributes, variants: [ "A: Tokomaki", "B: Sufolaki" ].map { |value|
        { variant_key: value[0], name: value, options: { "Version" => value }, full_price: BigDecimal("609.00") }
      })).prepared
      Imports::Decisions.new(prepared, by: "owner@example.com").link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
      Shopify::ProductPlan.call(prepared.reload)
    end

    it "keeps the description and the translations the shop has: no line is added to them" do
      plan = lettered_plan
      expect(plan.product["descriptionHtml"]).to include("<li>A: Tokomaki</li>")

      completion = described_class.call(plan, state_of(shop_product))

      expect(completion.additions.map(&:field).grep(/descriptionHtml|body_html/)).to be_empty
      expect(completion.kept.map(&:field).grep(/description|body_html/)).to be_empty
    end

    it "gives a product without a description the prepared one, as before: with its lines" do
      plan = lettered_plan
      completion = described_class.call(plan, state_of(shop_product(descriptionHtml: ""), { "de" => german, "fr" => {} }))

      expect(completion.additions.select { |addition| addition.field.match?(/descriptionHtml|body_html/) }.map { |addition| [ addition.field, addition.value ] }).to eq([
        [ "product.descriptionHtml", plan.product["descriptionHtml"] ], [ "translation.fr.body_html", plan.translations.last["descriptionHtml"] ]
      ])
    end
  end

  it "hands on the approved images only to a product without any image" do
    plan = linked_plan

    expect(added(described_class.call(plan, state_of(complete_product(plan, mediaCount: { "count" => 0 }))))).to eq([ [ "media", "#{plan.media.size} approved images" ] ])
    expect(described_class.call(plan, state_of(complete_product(plan, mediaCount: { "count" => 1 }))).additions).to be_empty
  end

  describe "the images the shop has" do
    def codes(completion) = completion.problems.map(&:code)

    it "are read for what the shop made of them: one it gave up on and one it is not finished with are reported, and neither is sent again" do
      plan = linked_plan
      failure = { "code" => "IMAGE_DOWNLOAD_FAILURE", "message" => "The image could not be downloaded." }
      images = [ shop_image(1), shop_image(2, status: "FAILED", errors: [ failure ]), shop_image(3, status: "PROCESSING") ]

      completion = described_class.call(plan, state_of(complete_product(plan, "media" => images)))

      expect(completion.additions).to be_empty
      expect(completion.image_trouble.map(&:to_h)).to eq([
        { code: "image_failed", blocks: false,
          detail: "The shop could not process 1 of the product's 3 images (IMAGE_DOWNLOAD_FAILURE: The image could not be downloaded.): look at its media in the shop. An image is not sent a second time." },
        { code: "images_processing", blocks: false, detail: "The shop is still processing 1 of the product's 3 images: read the shop again in a moment." }
      ])
    end

    it "say nothing while every one of them is processed" do
      plan = linked_plan

      expect(described_class.call(plan, state_of(complete_product(plan))).image_trouble).to be_empty
    end

    it "are the shop's own in a product the shop had before: how many they are is not compared" do
      plan = linked_plan

      expect(plan.target["origin"]).to eq("existing")
      expect(plan.media.size).not_to eq(4)
      expect(kept(described_class.call(plan, state_of(complete_product(plan)))).map(&:first)).not_to include("media")
    end

    it "are compared by their number in a product the import created: another number is a difference, and nothing is added or removed" do
      plan = linked_plan
      plan = plan.with(target: plan.target.merge("origin" => "created"))
      same = Array.new(plan.media.size) { |index| shop_image(index + 1) }

      expect(kept(described_class.call(plan, state_of(complete_product(plan, "media" => same))))).to be_empty

      completion = described_class.call(plan, state_of(complete_product(plan, "media" => same + [ shop_image(99) ])))

      expect(kept(completion)).to eq([ [ "media", "#{plan.media.size + 1} images", "#{plan.media.size} approved images" ] ])
      expect(completion.additions).to be_empty
    end
  end

  # Owner, 2026-12-11 (#58): new products get Shopify's standard category;
  # a product the shop had before keeps whatever it has.
  describe "Shopify's standard category" do
    let(:full_name) { "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" }
    let(:scale_models) { taxonomy_category("ae-2-2-8", "#{full_name} > Scale Models") }

    # The plan of a product the import created, read like any other.
    def created_plan
      prepared = prepare(supplier_listing(**attributes)).prepared
      read_shop_references
      prepared.create_shop_product!(shopify_product_id: ShopifyHelpers::SHOP_PRODUCT_ID, origin: "created", linked_by: "owner@example.com")
      Shopify::ProductPlan.call(prepared.reload)
    end

    def draft(plan, category) = complete_product(plan, "mediaCount" => { "count" => plan.media.size }, "category" => category)

    it "is neither added to nor listed for a product the shop had before, whether it has none or another" do
      plan = linked_plan

      [ nil, scale_models ].each do |category|
        completion = described_class.call(plan, state_of(complete_product(plan, "category" => category)))
        expect(completion).to have_attributes(additions: [], kept: [])
      end
    end

    it "is compared in a product the import created: another one, or none, is a difference, and nothing is added" do
      plan = created_plan
      expect(plan.product["category"]).to eq(ShopifyHelpers::STANDARD_CATEGORY)

      expect(described_class.call(plan, state_of(draft(plan, ShopifyHelpers::STANDARD_CATEGORY)))).to have_attributes(additions: [], kept: [])

      other = described_class.call(plan, state_of(draft(plan, scale_models)))
      expect(kept(other)).to eq([ [ "product.category", "#{full_name} > Scale Models", full_name ] ])
      expect(other.additions).to be_empty

      none = described_class.call(plan, state_of(draft(plan, nil)))
      expect(kept(none)).to eq([ [ "product.category", "(none)", full_name ] ])
      expect(none.additions).to be_empty
    end
  end

  describe "translations" do
    it "translate the title the product has in the shop, not the prepared one" do
      plan = linked_plan
      product = complete_product(plan, title: "Elden Ring - Messmer the Impaler | Resin Statue | by Dragon Studio")
      completion = described_class.call(plan, state_of(product, { "de" => { "body_html" => "<p>Text</p>" }, "fr" => french }))

      expect(added(completion)).to eq([ [ "translation.de.title", "Elden Ring - Messmer the Impaler | Resin-Statue | von Dragon Studio" ] ])
    end

    it "leave a title a person wrote in their own way without a translation" do
      plan = linked_plan
      completion = described_class.call(plan, state_of(complete_product(plan, title: "Messmer, the big one"), { "de" => { "body_html" => "<p>Text</p>" }, "fr" => french }))

      expect(completion.additions).to be_empty
    end

    it "do not take a language that was not read for a language without texts" do
      plan = linked_plan
      completion = described_class.call(plan, state_of(complete_product(plan), {}, locales: []))

      expect(completion.additions).to be_empty
    end

    it "name the options the shop's product has" do
      plan = linked_plan
      product = complete_product(
        plan, options: [ { "id" => "gid://shopify/ProductOption/1", "name" => "Scale" }, { "id" => "gid://shopify/ProductOption/2", "name" => "Edition" }, { "id" => "gid://shopify/ProductOption/3", "name" => "Size" } ],
              variants: [ shop_variant("sku" => sku, "selectedOptions" => [ { "name" => "Scale", "value" => "1:6" } ]) ]
      )
      completion = described_class.call(plan, state_of(product, { "de" => german, "fr" => french.merge("options" => { "Scale" => "Échelle" }) }))

      # "Edition" is "Edition" in German; "Size" is not an option the import knows.
      expect(completion.additions.map { |addition| [ addition.field, addition.target, addition.value ] }).to eq([
        [ "translation.de.option", "gid://shopify/ProductOption/1", "Maßstab" ], [ "translation.fr.option", "gid://shopify/ProductOption/2", "Édition" ]
      ])
    end
  end

  describe "the instalment plan" do
    it "is not added to goods in stock" do
      in_stock = linked_plan(availability: "in_stock")
      expect(in_stock.selling_plan).to be_nil
      expect(described_class.call(in_stock, state_of(complete_product(in_stock, groups: []))).additions.map(&:field)).not_to include("selling_plan")
    end

    it "is not added where the group belongs to an app the import knows no way into" do
      plan = linked_plan
      ShopReference.where(kind: "selling_plan_group").find_each { |row| row.update!(data: row.data.merge("app" => "Other App")) }
      plan = Shopify::ProductPlan.call(PreparedProduct.find(plan.prepared_id))

      expect(described_class.call(plan, state_of(complete_product(plan, groups: []))).additions).to be_empty
    end
  end

  describe "variants" do
    let(:two) do
      { scale: "1:4, 1:6", variants: [
        { variant_key: "regular", options: { "Edition" => "Regular", "Scale" => "1/6" }, full_price: BigDecimal("300") },
        { variant_key: "naughty", options: { "Edition" => "Naughty", "Scale" => "1/4 Scale" }, full_price: BigDecimal("520") }
      ] }
    end

    def shop_variants(*options)
      options.each_with_index.map do |selected, index|
        shop_variant("id" => "gid://shopify/ProductVariant/#{index + 1}", "selectedOptions" => selected.map { |name, value| { "name" => name, "value" => value } })
      end
    end

    it "are recognised by their SKU first" do
      plan = linked_plan(**two)
      variants = shop_variants({ "Version" => "B" }, { "Version" => "A" })
      variants.first["sku"] = plan.variants.first["sku"].upcase
      completion = described_class.call(plan, state_of(complete_product(plan, variants: variants)))

      expect(completion.variants).to eq("regular" => "gid://shopify/ProductVariant/1")
      expect(completion.problems.map { |problem| [ problem.code, problem.blocks ] }).to eq([ [ "variant_not_in_shop", false ] ])
    end

    it "are recognised by what they are, however the shop names its options, and get their SKU" do
      plan = linked_plan(**two)
      completion = described_class.call(plan, state_of(complete_product(plan, variants: shop_variants({ "Size" => "1/4" }, { "Size" => "1/6", "Version" => "regular" }))))

      expect(completion.variants).to eq("regular" => "gid://shopify/ProductVariant/2", "naughty" => "gid://shopify/ProductVariant/1")
      expect(completion.additions.select { |addition| addition.field == "variant.sku" }.map { |addition| [ addition.target, addition.value ] }).to eq([
        [ "gid://shopify/ProductVariant/2", plan.variants.first["sku"] ], [ "gid://shopify/ProductVariant/1", plan.variants.last["sku"] ]
      ])
      expect(completion.problems).to be_empty
    end

    it "are not guessed: a variant the shop's product does not have is not added, and two that fit are not chosen between" do
      plan = linked_plan(**two)

      without_options = described_class.call(plan, state_of(complete_product(plan, variants: [ shop_variant ])))
      expect(without_options.variants).to be_empty
      expect(without_options.problems.map(&:code)).to eq(%w[variant_not_in_shop variant_not_in_shop])
      expect(without_options.additions.map(&:field)).not_to include("variant.sku")
      expect(without_options).not_to be_blocked

      twice = described_class.call(plan, state_of(complete_product(plan, variants: shop_variants({ "Edition" => "Regular" }, { "Edition" => "Regular" }, { "Edition" => "Naughty" }))))
      expect(twice.variants).to eq("naughty" => "gid://shopify/ProductVariant/3")
    end

    it "do not share a variant of the shop: one that fits two planned variants is given to neither" do
      plan = linked_plan(**two.merge(variants: [
        { variant_key: "regular", options: { "Edition" => "Regular", "Scale" => "1/6" }, full_price: BigDecimal("300") },
        { variant_key: "naughty", options: { "Edition" => "Naughty", "Scale" => "1/6" }, full_price: BigDecimal("520") }
      ], scale: "1:6"))
      completion = described_class.call(plan, state_of(complete_product(plan, variants: shop_variants({ "Scale" => "1:6" }))))

      expect(completion.variants).to be_empty
    end
  end

  it "does not create a product again that the shop no longer has: a person decides" do
    plan = linked_plan
    completion = described_class.call(plan, state_of(nil))

    expect(completion).to be_blocked
    expect(completion.problems.map { |problem| [ problem.code, problem.detail ] }).to eq([
      [ "shop_product_missing", "The shop no longer has #{ShopifyHelpers::SHOP_PRODUCT_ID}. It is not created again: a person decides what becomes of the product." ]
    ])
    expect(completion).to have_attributes(additions: [], title: nil, status: nil)
  end

  it "has nothing to add for a product that is not prepared to the end" do
    plan = linked_plan
    prepared = PreparedProduct.find(plan.prepared_id)
    Imports::Decisions.new(prepared, by: "owner@example.com").exclude("Not for us.")
    plan = Shopify::ProductPlan.call(prepared.reload)

    expect(plan).to be_blocked
    expect(described_class.call(plan, state_of(shop_product)).additions).to be_empty
  end

  it "compares what it is given: it sends nothing, writes nothing and needs a plan with a product of the shop" do
    plan = linked_plan
    state = state_of(complete_product(plan, metafields: []))
    shopify_requests.clear
    rows = [ ShopProduct.count, ImportDecision.count, PreparedProduct.maximum(:updated_at) ]

    completion = described_class.call(plan, state)

    expect(shopify_requests).to be_empty
    expect([ ShopProduct.count, ImportDecision.count, PreparedProduct.maximum(:updated_at) ]).to eq(rows)
    expect(JSON.parse(JSON.generate(completion.as_json))["additions"].first).to include("field" => "metafield.franchise", "shows" => "Elden Ring")
    expect { described_class.call(plan.with(target: nil), state) }.to raise_error(ArgumentError)
  end
end
