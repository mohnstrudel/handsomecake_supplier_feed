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

  describe "sha256" do
    let(:digest) { "a" * 64 }
    let(:image) { create(:product_image, content_hash: "etag-1", sha256: digest, sha256_at: 1.day.ago) }

    it "accepts only a SHA-256 in hexadecimal" do
      expect(build(:product_image, sha256: digest)).to be_valid
      expect(build(:product_image, sha256: "abc")).not_to be_valid
      expect(build(:product_image, sha256: "Z" * 64)).not_to be_valid
    end

    it "is forgotten when the image gets another URL" do
      image.update!(original_url: "https://cdn.example.com/images/original/replaced.jpg")

      expect(image.reload).to have_attributes(sha256: nil, sha256_at: nil)
      expect(image).not_to be_hashed
    end

    it "is forgotten when the CDN reports a different file under the same URL" do
      image.update!(content_hash: "etag-2")

      expect(image.reload.sha256).to be_nil
    end

    it "is kept when nothing about the file changed" do
      image.update!(position: 9, last_verified_at: Time.current, content_hash: "etag-1")

      expect(image.reload.sha256).to eq(digest)
    end

    it "is kept when an ETag appears or disappears, which says nothing about the file" do
      image.update!(content_hash: nil)
      expect(image.reload.sha256).to eq(digest)

      image.update!(content_hash: "etag-1")
      expect(image.reload.sha256).to eq(digest)
    end
  end
end
