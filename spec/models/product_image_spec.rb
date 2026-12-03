require "rails_helper"

RSpec.describe ProductImage do
  describe "original_url" do
    def image_with(url)
      build(:product_image, original_url: url)
    end

    it "accepts an https URL, with or without a query string" do
      [
        "https://cdn11.bigcommerce.com/s-abc/images/stencil/original/products/21577/1/a.jpg?c=2",
        "https://cdn.example.com/a.png"
      ].each do |url|
        expect(image_with(url)).to be_valid, "expected #{url.inspect} to be accepted"
      end
    end

    it "rejects everything that is not exactly one https URL" do
      [
        "http://cdn.example.com/a.jpg",
        "javascript:alert(1)//https://cdn.example.com/a.jpg",
        "https://cdn.example.com/a.jpg\njavascript:alert(1)",
        "https://cdn.example.com/a.jpg https://evil.example.com/b.jpg",
        "https://cdn.example.com/a.jpg\"><script>",
        "https://user:secret@cdn.example.com/a.jpg",
        "https:///a.jpg",
        "//cdn.example.com/a.jpg",
        "/images/a.jpg",
        "data:image/png;base64,AAAA",
        ""
      ].each do |url|
        expect(image_with(url)).not_to be_valid, "expected #{url.inspect} to be rejected"
      end
    end
  end
end
