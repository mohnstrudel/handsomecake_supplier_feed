require "rails_helper"

RSpec.describe Synchronization::ManualImport do
  let!(:supplier) { create(:fnc_supplier) }
  let(:url) { fnc_url("messmer") }

  it "registers a pending product for a valid supplier product URL and asks for it to be fetched" do
    result = described_class.new(url).call

    expect(result).to have_attributes(created: true, supplier: supplier)
    expect(result.product).to have_attributes(source_url: url, extraction_status: "pending", external_id: nil, supplier: supplier)
    expect(result.product.refetch_requested_at).to be_present
    expect(result.product.raw_data["manual_import"]).to be_present
  end

  it "normalises the URL, so the same product is never registered twice" do
    first = described_class.new(url).call
    second = described_class.new("  https://fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led?ref=mail#top ").call

    expect(second.created).to be(false)
    expect(second.product).to eq(first.product)
    expect(Product.count).to eq(1)
  end

  it "recognises a product that is already known under its supplier ID" do
    existing = create(:product, :published, supplier: supplier, external_id: "21577", source_url: url)
    result = described_class.new(url).call

    expect(result).to have_attributes(created: false, product: existing)
    expect(existing.reload.refetch_requested_at).to be_present
  end

  it "makes no request by itself" do
    described_class.new(url).call

    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end

  describe "URL validation" do
    [
      [ "a blank value", "" ],
      [ "plain text", "messmer statue" ],
      [ "another website", "https://example.com/pre-order-singularity-studio-messmer-with-led/" ],
      [ "a look-alike host", "https://www.fanaticanimestore.com.evil.example/pre-order-x/" ],
      [ "plain http", "http://www.fanaticanimestore.com/pre-order-singularity-studio-messmer-with-led/" ],
      [ "credentials in the URL", "https://www.fanaticanimestore.com@evil.example/pre-order-x/" ],
      [ "a non-default port", "https://www.fanaticanimestore.com:8443/pre-order-x/" ],
      [ "an IP address", "https://127.0.0.1/pre-order-x/" ],
      [ "the cloud metadata address", "http://169.254.169.254/latest/meta-data/" ],
      [ "a catalog page", "https://www.fanaticanimestore.com/shop-all/?sort=newest" ],
      [ "the cart", "https://www.fanaticanimestore.com/cart.php" ],
      [ "a nested path", "https://www.fanaticanimestore.com/products/anime/" ],
      [ "the storefront API", "https://www.fanaticanimestore.com/remote/v1/product-attributes/21577" ],
      [ "a file URL", "file:///etc/passwd" ],
      [ "a javascript URL", "javascript:alert(1)" ],
      [ "an over-long URL", "https://www.fanaticanimestore.com/#{'a' * 600}/" ]
    ].each do |description, candidate|
      it "rejects #{description}" do
        expect { described_class.new(candidate).call }.to raise_error(Suppliers::UnsupportedUrlError)
        expect(Product.count).to eq(0)
      end
    end

    it "rejects URLs of a supplier that is not active" do
      supplier.update!(active: false)

      expect { described_class.new(url).call }.to raise_error(Suppliers::UnsupportedUrlError)
    end
  end
end
