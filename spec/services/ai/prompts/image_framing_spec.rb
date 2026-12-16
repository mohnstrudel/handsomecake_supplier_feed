require "rails_helper"

# The question of the image framing (docs/AI.md, "The image framing").
RSpec.describe Ai::Prompts::ImageFraming do
  def objects(schema)
    return [] unless schema.is_a?(Hash)

    own = schema["type"] == "object" ? [ schema ] : []
    own + schema.values.flat_map { |value| value.is_a?(Array) ? value.flat_map { |item| objects(item) } : objects(value) }
  end

  it "has a strict schema: no other field, every field required" do
    expect(objects(described_class::SCHEMA).size).to eq(2)
    objects(described_class::SCHEMA).each do |object|
      expect(object["additionalProperties"]).to be(false)
      expect(object["required"]).to match_array(object["properties"].keys)
    end
    expect(described_class::SCHEMA.dig("properties", "photos", "items", "properties").keys)
      .to eq(%w[number kind framing position fill detail view closer_view_of confidence])
  end

  # A change of the instructions or the schema without a new VERSION would
  # serve the answers to the old question for the new one (AGENTS.md).
  it "names its version for exactly these instructions and this schema" do
    digest = Digest::SHA256.hexdigest("#{described_class::INSTRUCTIONS}\n#{JSON.generate(described_class::SCHEMA)}")

    expect([ described_class::VERSION, digest ]).to eq([ "1", "49155bab0ca08493c87f3ac1c5db8b78a7d3dfacafd384d14c2739fa20fa3f1a" ])
  end

  it "asks about the photos alone, never which one is best, first or second" do
    expect(described_class::INSTRUCTIONS).to include("You do not judge which photo is best, and you rank nothing.")
    expect(described_class::INSTRUCTIONS).not_to match(/\b(score|first image|second image|hover)\b/i)
  end

  it "sends the sheets with their numbers and nothing else" do
    sheets = [ [ 1..9 ], [ 10..11 ] ].each_with_index.map do |(numbers), index|
      Ai::Photos::Sheet.new(numbers: numbers.to_a, verdicts: [], part: Ai::ImagePart.new(identity: "sheet-#{index}", path: "/dev/null", width: 1, height: 1))
    end

    request = described_class.request(sheets, model: "gpt-6-luna")

    expect(request).to have_attributes(purpose: "image_framing", prompt_version: "1", schema_name: "image_framing", max_output_tokens: 5_000)
    expect(request.texts.map(&:text)).to eq([ "11 photos of one statue on 2 contact sheets, in the order that follows.\nSheet 1: photos 1, 2, 3, 4, 5, 6, 7, 8, 9.\nSheet 2: photos 10, 11." ])
    expect(request.images.map(&:identity)).to eq(%w[sheet-0 sheet-1])
  end
end
