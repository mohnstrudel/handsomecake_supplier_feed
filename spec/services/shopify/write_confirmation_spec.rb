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

  it "is never confirmed when no shop is configured, whatever was named" do
    expect(confirmation(shop: "", domain: nil).missing).to eq(:shop)
    expect(confirmation(shop: nil, domain: nil).confirmed?).to be(false)
  end

  # The fourth place that writes names one franchise where the others name
  # products (#115).
  describe "for a franchise's entry" do
    def of_franchise(by: "anna@example.com", franchise: 7, shop: "test-shop.myshopify.com", domain: "test-shop.myshopify.com")
      described_class.new(by: by, franchise: franchise, shop: shop, domain: domain)
    end

    it "is confirmed when a person said who, which franchise and which shop" do
      expect(of_franchise).to be_confirmed
      expect(of_franchise).to have_attributes(franchise: 7, products: [], missing: nil)
    end

    it "needs the name, the franchise and the configured shop, exactly as a push does" do
      expect(of_franchise(by: " ").missing).to eq(:name)
      expect(of_franchise(franchise: nil).missing).to eq(:franchise)
      expect(of_franchise(shop: "other-shop.myshopify.com").missing).to eq(:shop)
      expect(of_franchise(shop: "").missing).to eq(:shop)
      expect(of_franchise(domain: nil).missing).to eq(:shop)
      expect(of_franchise(domain: "").confirmed?).to be(false)
    end

    it "is of products or of one franchise, never of both, and of nothing is not confirmed" do
      expect { described_class.new(by: "Anna", products: [ 1 ], franchise: 7, shop: "test-shop.myshopify.com", domain: "test-shop.myshopify.com") }.to raise_error(ArgumentError, /not of both/)
      expect { described_class.new(by: "Anna", products: [], franchise: 7, shop: "test-shop.myshopify.com", domain: "test-shop.myshopify.com") }.to raise_error(ArgumentError)
      expect(described_class.new(by: "Anna", shop: "test-shop.myshopify.com", domain: "test-shop.myshopify.com").missing).to eq(:franchise)
      # A push that names a franchise as well is not let through by the franchise: products are still asked for.
      expect(confirmation(products: []).missing).to eq(:products)
    end
  end

  it "reads the configured shop when it is asked, not when the code was loaded" do
    with_env("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
      expect(described_class.new(by: "Anna", products: [ 1 ], shop: "test-shop.myshopify.com")).to be_confirmed
    end
    expect(described_class.new(by: "Anna", products: [ 1 ], shop: "test-shop.myshopify.com")).not_to be_confirmed
  end
end
