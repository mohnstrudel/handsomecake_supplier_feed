require "rails_helper"

# A product of the shop as it is now, read with queries.
RSpec.describe Shopify::ProductState do
  include ShopifyHelpers

  def read(product, translations = {}, locales: %w[de fr])
    stub_shop_references(shop_product_answers(product, translations))
    described_class.read(ShopifyHelpers::SHOP_PRODUCT_ID, locales: locales, client: shopify_client)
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
      "id" => "gid://shopify/ProductVariant/7201", "sku" => "old-sku", "price" => "600.00", "cost" => "322.52", "tracked" => true,
      "inventoryPolicy" => "DENY", "inventory_item_id" => "gid://shopify/InventoryItem/7301", "options" => { "Scale" => "1:6" }
    } ])
    expect(state.translations).to eq(
      "de" => { "title" => "Titel", "body_html" => "<p>Text</p>", "options" => { "Scale" => "Maßstab" } }, "fr" => { "options" => {} }
    )
    expect(state).not_to be_default_variant_only
  end

  it "sends queries only, one for the product and one per language, and asks for the shop's own metafields" do
    read(shop_product)

    expect(shopify_operations).to eq(%w[ProductState ProductStateTranslations ProductStateTranslations])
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
