require "rails_helper"

RSpec.describe Shopify::WriteConfirmation do
  def confirmation(by: "Anna", products: [ 12 ], shop: "test-shop.myshopify.com", domain: "test-shop.myshopify.com")
    described_class.new(by: by, products: products, shop: shop, domain: domain)
  end

  it "is confirmed when a person said who, which products and which shop" do
    expect(confirmation).to be_confirmed
    expect(confirmation.missing).to be_nil
  end

  it "needs a name" do
    expect(confirmation(by: nil).missing).to eq(:name)
    expect(confirmation(by: "  ").missing).to eq(:name)
    expect(confirmation(by: "").confirmed?).to be(false)
  end

  it "needs the products" do
    expect(confirmation(products: []).missing).to eq(:products)
    expect(confirmation(products: [ nil ]).missing).to eq(:products)
    expect(confirmation(products: nil).confirmed?).to be(false)
  end

  it "needs the configured shop, exactly" do
    expect(confirmation(shop: nil).missing).to eq(:shop)
    expect(confirmation(shop: "other-shop.myshopify.com").missing).to eq(:shop)
    expect(confirmation(shop: "Test-Shop.myshopify.com").missing).to eq(:shop)
    expect(confirmation(shop: " test-shop.myshopify.com ").missing).to be_nil
  end

  it "is never confirmed when no shop is configured, whatever was typed" do
    expect(confirmation(shop: "", domain: nil).missing).to eq(:shop)
    expect(confirmation(shop: nil, domain: nil).confirmed?).to be(false)
  end

  it "reads the configured shop when it is asked, not when the code was loaded" do
    with_env("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
      expect(described_class.new(by: "Anna", products: [ 1 ], shop: "test-shop.myshopify.com")).to be_confirmed
    end
    expect(described_class.new(by: "Anna", products: [ 1 ], shop: "test-shop.myshopify.com")).not_to be_confirmed
  end
end
