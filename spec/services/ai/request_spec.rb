require "rails_helper"

RSpec.describe Ai::Request do
  def image(identity: "sheet:v1:abc", detail: "high", path: "/tmp/a.jpg")
    Ai::ImagePart.new(path: path, identity: identity, width: 1536, height: 1536, detail: detail)
  end

  describe "#fingerprint" do
    it "is the same for the same question" do
      expect(ai_request.fingerprint).to eq(ai_request.fingerprint)
      expect(ai_request.fingerprint).to match(/\A[0-9a-f]{64}\z/)
    end

    it "changes with everything that can change the answer" do
      base = ai_request.fingerprint
      variations = {
        model: "gpt-6.1-terra", prompt_version: "test-2", rules_version: "2026-12-08.1", reasoning_effort: "high",
        instructions: "Answer in JSON, briefly.", purpose: "other", max_output_tokens: 2_000, provider: "other",
        schema: { "type" => "object", "additionalProperties" => false, "required" => [], "properties" => {} },
        schema_name: "other", parts: [ Ai::TextPart.new(text: "What else is shown?") ]
      }

      fingerprints = variations.map { |key, value| ai_request(key => value).fingerprint }

      expect(fingerprints).not_to include(base)
      expect(fingerprints.uniq.size).to eq(variations.size)
    end

    it "identifies an image by what it shows, not by where the file lies" do
      first = ai_request(parts: [ image(path: "/tmp/run-1/sheet.jpg") ]).fingerprint
      second = ai_request(parts: [ image(path: "/tmp/run-2/sheet.jpg") ]).fingerprint
      other_image = ai_request(parts: [ image(identity: "sheet:v1:def") ]).fingerprint
      other_detail = ai_request(parts: [ image(detail: "low") ]).fingerprint

      expect(second).to eq(first)
      expect([ other_image, other_detail ]).not_to include(first)
    end

    it "depends on the order of the parts" do
      a = Ai::TextPart.new(text: "a")
      b = Ai::TextPart.new(text: "b")

      expect(ai_request(parts: [ a, b ]).fingerprint).not_to eq(ai_request(parts: [ b, a ]).fingerprint)
    end
  end

  it "takes the reasoning effort from the settings unless told otherwise" do
    request = described_class.new(model: "gpt-6-luna", purpose: "p", prompt_version: "1", instructions: "i", parts: [], schema_name: "s", schema: {}, max_output_tokens: 10)

    expect(request).to have_attributes(provider: "openai", reasoning_effort: "low", rules_version: nil)
  end
end
