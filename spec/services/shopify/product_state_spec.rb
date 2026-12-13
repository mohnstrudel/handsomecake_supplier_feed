require "rails_helper"

# A product of the shop as it is now, read with queries.
RSpec.describe Shopify::ProductState do
  include ShopifyHelpers

  def read(product, translations = {}, locales: %w[de fr], **options)
    stub_shop_references(shop_product_answers(product, translations))
    described_class.read(ShopifyHelpers::SHOP_PRODUCT_ID, locales: locales, client: shopify_client, **options)
  end

  # What the first draft the import created looked like (2026-12-08): six
  # channels, none of them published, because a draft is published nowhere.
  it "counts a channel a draft is staged for: the product is selected for it" do
    product = shop_product(channels: [], status: "DRAFT")
    product["resourcePublicationsV2"]["nodes"] = %w[gid://shopify/Publication/21 gid://shopify/Publication/22].map do |id|
      { "isPublished" => false, "publication" => { "id" => id } }
    end

    expect(read(product).publications).to eq(%w[gid://shopify/Publication/21 gid://shopify/Publication/22])
  end

  it "reads what a completion compares: fields, variants, metafields, channels, selling plan groups and translations" do
    product = shop_product(
      variants: [ shop_variant("sku" => "old-sku", "selectedOptions" => [ { "name" => "Scale", "value" => "1:6" } ]) ],
      metafields: [ { "key" => "franchise", "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" } ],
      groups: [ { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } ],
      channels: [ "gid://shopify/Publication/21" ], options: [ { "id" => "gid://shopify/ProductOption/7101", "name" => "Scale" } ]
    )

    state = read(product, { "de" => { "title" => "Titel", "body_html" => "<p>Text</p>", "options" => { "Scale" => "Maßstab" } } })

    expect(state).to have_attributes(
      id: ShopifyHelpers::SHOP_PRODUCT_ID, title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio", status: "ACTIVE", vendor: "Dragon Studio",
      product_type: "Collectibles > Video Games > Figurines", tags: [ "SMM" ], template: "free-shipping-product",
      description_html: "<p>The shop's own text.</p>", media_count: 4, publications: [ "gid://shopify/Publication/21" ],
      selling_plan_groups: [ { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" } ],
      metafields: { "franchise" => { "type" => "metaobject_reference", "value" => "gid://shopify/Metaobject/101" } },
      options: [ { "id" => "gid://shopify/ProductOption/7101", "name" => "Scale" } ]
    )
    expect(state.variants).to eq([ {
      "id" => "gid://shopify/ProductVariant/7201", "sku" => "old-sku", "price" => "600.00", "compareAtPrice" => nil, "cost" => "322.52", "tracked" => true,
      "inventoryPolicy" => "DENY", "inventory_item_id" => "gid://shopify/InventoryItem/7301", "options" => { "Scale" => "1:6" }
    } ])
    expect(state.translations).to eq(
      "de" => { "title" => "Titel", "body_html" => "<p>Text</p>", "options" => { "Scale" => "Maßstab" } }, "fr" => { "options" => {} }
    )
    expect(state).not_to be_default_variant_only
  end

  # The standard category a push that created the product compares (#58).
  describe "Shopify's standard category" do
    it "is read with its ID and full name, and is none where the product has none" do
      expect(read(shop_product("category" => ShopifyHelpers::STANDARD_CATEGORY.merge("name" => "Collectibles"))).category).to eq(
        "id" => "gid://shopify/TaxonomyCategory/ae-2-2", "fullName" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles"
      )
      expect(read(shop_product).category).to be_nil
      expect(shopify_requests.detect { |body| Shopify::Document.name(body["query"]) == "ProductState" }["query"]).to include("category { id fullName }")
    end

    it "is an error where the answer does not have the field: a category that was not read would look missing" do
      expect { read(shop_product.except("category")) }.to raise_error(Shopify::Error, /has no category field: its state was not read/)
    end
  end

  # What a discount starts from, and what lets it start (#14).
  describe "the compare-at price" do
    it "is read per variant, and is none where the variant has none" do
      state = read(shop_product(variants: [ shop_variant("compareAtPrice" => "650.00"), shop_variant("id" => "gid://shopify/ProductVariant/7202") ]))

      expect(state.variants.map { |variant| variant["compareAtPrice"] }).to eq([ "650.00", nil ])
      expect(shopify_requests.detect { |body| Shopify::Document.name(body["query"]) == "ProductState" }["query"]).to include("price compareAtPrice")
    end

    it "is an error where a variant of the answer does not have the field: a compare-at price that was not read would look absent" do
      product = shop_product(variants: [ shop_variant, shop_variant("id" => "gid://shopify/ProductVariant/7202").except("compareAtPrice") ])

      expect { read(product) }.to raise_error(Shopify::Error, /variant without a compareAtPrice field: its state was not read/)
    end
  end

  it "tells a published channel from a staged one: an active product is shown where it is selected" do
    expect(read(shop_product(channels: %w[gid://shopify/Publication/21 gid://shopify/Publication/22]))).to have_attributes(
      publications: %w[gid://shopify/Publication/21 gid://shopify/Publication/22], published: %w[gid://shopify/Publication/21 gid://shopify/Publication/22]
    )
    expect(read(shop_product(status: "DRAFT"))).to have_attributes(publications: [ "gid://shopify/Publication/21" ], published: [])
  end

  describe "the images" do
    it "are read one by one with the status the shop gives each" do
      failure = { "code" => "IMAGE_DOWNLOAD_FAILURE", "message" => "The image could not be downloaded." }
      state = read(shop_product("media" => [ shop_image(1), shop_image(2, status: "PROCESSING"), shop_image(3, status: "FAILED", errors: [ failure ]), shop_image(4, status: "UPLOADED") ]))

      expect(state.media_count).to eq(4)
      expect(state.media.map { |image| image.values_at("id", "status") }).to eq([
        %w[gid://shopify/MediaImage/7401 READY], %w[gid://shopify/MediaImage/7402 PROCESSING], %w[gid://shopify/MediaImage/7403 FAILED], %w[gid://shopify/MediaImage/7404 UPLOADED]
      ])
      expect(state.media_waiting.map { |image| image["id"][/\d+\z/] }).to eq(%w[7402 7404])
      expect(state.media_failed.sole).to include("type" => "IMAGE", "errors" => [ "IMAGE_DOWNLOAD_FAILURE: The image could not be downloaded." ])
    end

    it "are all read, page by page: an image that was not read would not be checked" do
      pages = { nil => [ page([ shop_image(1), shop_image(2) ], more: true, cursor: "after-2") ], "after-2" => [ page([ shop_image(3, status: "FAILED") ]) ] }
      stub_shop_references(shop_product_answers(shop_product).merge(
        "ProductStateMedia" => ->(variables) { shopify_ok({ "product" => { "media" => pages.fetch(variables["after"]).first } }) }
      ))

      state = described_class.read(ShopifyHelpers::SHOP_PRODUCT_ID, client: shopify_client)

      expect(state.media.map { |image| image["status"] }).to eq(%w[READY READY FAILED])
      expect(shopify_requests.select { |body| Shopify::Document.name(body["query"]) == "ProductStateMedia" }.map { |body| body["variables"]["after"] }).to eq([ nil, "after-2" ])
    end

    it "can be read alone: what a push waits for after it sent some" do
      stub_shop_references(shop_product_answers(shop_product("media" => [ shop_image(1, status: "PROCESSING") ])))

      expect(described_class.media("7001", client: shopify_client)).to eq([ { "id" => "gid://shopify/MediaImage/7401", "status" => "PROCESSING", "type" => "IMAGE", "errors" => [] } ])
      expect(shopify_operations).to eq(%w[ProductStateMedia])
    end
  end

  describe "the stock" do
    let(:location) { "gid://shopify/Location/11" }
    let(:held) { [ { "locationId" => location, "name" => "available", "quantity" => 2 } ] }

    it "is not read unless a location is named: a variant then says nothing about it" do
      state = read(shop_product(variants: [ shop_variant("stock" => held) ]))

      expect(state.variants.sole).not_to have_key("available")
      expect(shopify_operations).not_to include("ProductStateStock")
    end

    it "is what is available at that location, and nil where the shop keeps none there" do
      elsewhere = [ { "locationId" => "gid://shopify/Location/12", "name" => "available", "quantity" => 5 } ]
      variants = [ shop_variant("stock" => held), shop_variant("id" => "gid://shopify/ProductVariant/7202", "stock" => elsewhere) ]

      state = read(shop_product(variants: variants), stock_at: location)

      expect(state.variants.map { |variant| variant["available"] }).to eq([ 2, nil ])
      expect(shopify_requests.detect { |body| Shopify::Document.name(body["query"]) == "ProductStateStock" }["variables"]).to eq("id" => ShopifyHelpers::SHOP_PRODUCT_ID, "location" => location)
    end
  end

  it "sends queries only: the product, its images, one per language, and asks for the shop's own metafields" do
    read(shop_product)

    expect(shopify_operations).to eq(%w[ProductState ProductStateMedia ProductStateTranslations ProductStateTranslations])
    expect(shopify_requests.map { |body| Shopify::Document.operations(body["query"]) }.flatten.uniq).to eq(%w[query])
    expect(shopify_requests.first["variables"]).to eq("id" => ShopifyHelpers::SHOP_PRODUCT_ID, "namespace" => "hsmc_meta")
    expect(shopify_requests.last["variables"]).to eq("id" => ShopifyHelpers::SHOP_PRODUCT_ID, "locale" => "fr")
  end

  it "knows a product without options, and what is empty is nil" do
    state = read(shop_product(vendor: "", productType: "", descriptionHtml: "", templateSuffix: nil, tags: []), locales: [])

    expect(state).to be_default_variant_only
    expect(state).to have_attributes(vendor: nil, product_type: nil, description_html: nil, template: nil, tags: [], translations: {})
    expect(state.variants.first).to include("sku" => nil, "options" => { "Title" => "Default Title" })
  end

  it "is nil for a product the shop does not have, and takes the product's number as well" do
    stub_shop_references

    expect(described_class.read("7001", client: shopify_client)).to be_nil
    expect(shopify_requests.sole["variables"]["id"]).to eq(ShopifyHelpers::SHOP_PRODUCT_ID)
  end

  it "is an error when a list did not fit into the answer: what was not read would look missing" do
    product = shop_product
    product["metafields"]["pageInfo"]["hasNextPage"] = true

    expect { read(product) }.to raise_error(Shopify::Error, /more metafields than one answer holds/)
  end
end
