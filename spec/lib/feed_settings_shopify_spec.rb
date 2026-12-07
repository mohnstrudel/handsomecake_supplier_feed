require "rails_helper"

RSpec.describe FeedSettings do
  describe "the shop" do
    it "is not configured by default" do
      expect(described_class.shopify_shop_domain).to be_nil
      expect(described_class.shopify_configured?).to be(false)
      expect(described_class.shopify_api_version).to eq("2026-10")
    end

    it "takes the permanent myshopify.com domain, however it is written" do
      [ "handsomecake.myshopify.com", " HandsomeCake.myshopify.com ", "https://handsomecake.myshopify.com/" ].each do |value|
        with_env("SHOPIFY_SHOP_DOMAIN" => value) { expect(described_class.shopify_shop_domain).to eq("handsomecake.myshopify.com") }
      end
    end

    it "takes nothing else for the shop, so that a credential is never sent to another host" do
      [ "handsomecake.com", "evil.example.com/handsomecake.myshopify.com", "handsomecake.myshopify.com.evil.example", "handsomecake.myshopify.com/admin",
        "handsomecake.myshopify.com:8443", "user@handsomecake.myshopify.com", ".myshopify.com", "http://handsomecake.myshopify.com" ].each do |value|
        with_env("SHOPIFY_SHOP_DOMAIN" => value, "SHOPIFY_ADMIN_TOKEN" => "shpat_x") do
          expect(described_class.shopify_shop_domain).to be_nil, "#{value} was accepted"
          expect(described_class.shopify_configured?).to be(false)
        end
      end
    end

    it "is configured with a domain and either kind of credentials" do
      with_env("SHOPIFY_SHOP_DOMAIN" => "handsomecake.myshopify.com") do
        expect(described_class.shopify_configured?).to be(false)
        with_env("SHOPIFY_ADMIN_TOKEN" => "shpat_x") { expect(described_class.shopify_configured?).to be(true) }
        with_env("SHOPIFY_CLIENT_ID" => "id") { expect(described_class.shopify_configured?).to be(false) }
        with_env("SHOPIFY_CLIENT_ID" => "id", "SHOPIFY_CLIENT_SECRET" => "secret") { expect(described_class.shopify_configured?).to be(true) }
      end
    end

    it "pins an API version of the quarterly form and ignores anything else" do
      with_env("SHOPIFY_API_VERSION" => "2027-01") { expect(described_class.shopify_api_version).to eq("2027-01") }
      %w[unstable latest 2026-11 2026-10/../x 26-10].each do |value|
        with_env("SHOPIFY_API_VERSION" => value) { expect(described_class.shopify_api_version).to eq("2026-10") }
      end
    end
  end
end
