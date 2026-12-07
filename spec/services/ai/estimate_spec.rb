require "rails_helper"

RSpec.describe Ai::Estimate do
  describe ".image_tokens" do
    it "counts 32 px patches and applies the multiplier" do
      # 1536 x 1536: 48 x 48 = 2,304 patches, x 1.2 = 2,764.8
      expect(described_class.image_tokens(width: 1536, height: 1536)).to eq(2_765)
      # 768 x 512: 24 x 16 = 384 patches
      expect(described_class.image_tokens(width: 768, height: 512)).to eq(461)
    end

    it "rounds partial patches up" do
      expect(described_class.image_patches(width: 33, height: 33)).to eq(4)
    end

    it "caps a high-detail image at the patch budget, as the provider scales it down" do
      expect(described_class.image_patches(width: 2048, height: 2048, detail: "high")).to eq(2_500)
      expect(described_class.image_tokens(width: 2048, height: 2048, detail: "high")).to eq(3_000)
    end

    it "fits a low-detail image into 512 px" do
      expect(described_class.image_patches(width: 2048, height: 1024, detail: "low")).to eq(16 * 8)
    end

    it "keeps the original size for other detail levels, up to the per-image limit" do
      expect(described_class.image_patches(width: 2048, height: 2048, detail: "original")).to eq(4_096)
      expect(described_class.image_patches(width: 10_000, height: 10_000, detail: "auto")).to eq(30_000)
    end
  end

  describe ".input_tokens" do
    it "adds instructions, schema, texts and images, erring on the high side" do
      request = ai_request(
        text: "a" * 300,
        parts: [ Ai::TextPart.new(text: "a" * 300), Ai::ImagePart.new(path: "/nowhere.jpg", identity: "x", width: 1536, height: 1536) ]
      )

      text = described_class.text_tokens(request.instructions) + described_class.text_tokens(JSON.generate(request.schema)) + 100
      expect(described_class.input_tokens(request)).to eq(60 + text + 2_765)
    end
  end
end
