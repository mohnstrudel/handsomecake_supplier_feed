require "rails_helper"

# What the photos say a letter stands for (docs/AI.md, "What the photos say
# of a letter"; owner, 2026-12-23, #117): the question, and the six checks
# of code, each of which alone leaves every letter without a line.
RSpec.describe Ai::Tasks::DescribeVersions do
  let(:product) { create(:product, original_title: "Some Studio 1:6 Tokomaki", character: "Tokomaki") }
  let(:values) { %w[A B] }
  let(:offered) { values }
  let(:description) { nil }
  let(:cut) { Imports::ListingDescription.new(description) }
  let(:rule) do
    variants = values.each_with_index.map { |value, index| Imports::VersionLines::Variant.new(variant_key: "v#{index}", edition: ("A".."Z").to_a[index], options: { "Version" => value }) }
    Imports::VersionLines.new(variants: variants, description: cut, offered: offered.map { |value| { "Version" => value } }, supplier: [ "Some Shop" ])
  end
  let(:loaded) { [] }
  # Held for the example: a Tempfile nobody holds is deleted with its object.
  let(:files) { [] }

  before { seed_ai_prices }

  def photos(count = 3)
    Array.new(count) do |index|
      Ai::ImagePart.new(identity: "photo-#{index}") do
        loaded << index
        file = Tempfile.new([ "photo", ".jpg" ]).tap { |photo| photo.write("photo #{index}") && photo.flush }
        files << file
        Struct.new(:path, :width, :height).new(file.path, 768, 768)
      end
    end
  end

  def entry(version, text, **changes)
    { "version" => version, "photos" => [ version ], "lines" => [], "identified_by" => "label", "sets_apart" => text, "certainty" => "high" }.merge(changes.stringify_keys)
  end

  def two(first = {}, second = {}) = [ entry(1, "red dress", **first), entry(2, "blue dress", **second) ]

  def answer(versions, same_contents: "yes") = openai_http(openai_answer({ "same_contents" => same_contents, "versions" => versions }))

  def ask(versions, **options)
    stub_openai(answer(versions, **options))
    read
  end

  def read
    names = Imports::LineNames.new(title: product.original_title, characters: "Tokomaki & Kim Dokja & Red", franchises: [ "Blue Tale" ], values: Imports::ShopValues.new)
    described_class.new(client: model_client).call(product, rule: rule, title: product.original_title, names: names, photos: photos, description: cut)
  end

  def phrases(result) = result.lines.transform_values(&:text)

  it "gives every version its words, with the photos that show it" do
    result = ask(two({ photos: [ 3, 1 ] }))

    expect(result).to have_attributes(result: "answered", why: nil, cached: false)
    expect(phrases(result)).to eq("A" => "red dress", "B" => "blue dress")
    expect(result.lines["A"]).to have_attributes(photos: [ 1, 3 ], identified_by: "label")
  end

  it "reads the answer by the versions' numbers and not by its order" do
    expect(phrases(ask(two.reverse))).to eq("A" => "red dress", "B" => "blue dress")
  end

  describe "the question" do
    let(:description) { "A stunning statue <of> Tokomaki\nPrice: 300 USD\nDeposit: 50 USD" }

    it "carries the title, the versions, the lines of the description code kept and the photos, by the variant model, and no price" do
      with_env("AI_VARIANT_MODEL" => "gpt-6.2-sol") { ask(two) }
      body = openai_requests.sole

      expect(body["model"]).to eq("gpt-6.2-sol")
      expect(openai_schema(body)).to eq("version_lines")
      expect(openai_text(body)).to eq(<<~TEXT.strip)
        <listing>
        Title: Some Studio 1:6 Tokomaki
        Option: Version
        Version 1: A
        Version 2: B
        </listing>

        <description>
        Line 1: A stunning statue ‹of› Tokomaki
        </description>

        The 3 photos that follow are numbered 1 to 3.
      TEXT
      expect(openai_images(body).size).to eq(3)
      expect(body["instructions"]).not_to include("Tokomaki")
    end

    it "is asked once: the same question is answered from the cache, without a photo being fetched" do
      ask(two)
      loaded.clear

      expect(read).to have_attributes(result: "answered", cached: true)
      expect(openai_requests.size).to eq(1)
      expect(loaded).to be_empty
    end

    it "asks for no letter, tier, name, price or scale in its schema" do
      fields = Ai::Prompts::VersionLines::SCHEMA.dig("properties", "versions", "items", "properties").keys
      expect(fields).to eq(%w[version photos lines identified_by sets_apart certainty])
    end
  end

  def self.refuses(why, title, &versions)
    it "gives no line at all where #{title}" do
      result = ask(instance_exec(&versions))
      expect(result).to have_attributes(result: "unsure", lines: {}, why: why)
    end
  end

  describe "check 1: the form" do
    form = "the model's answer is not in the form the question asks for"
    once = "the model did not answer once for every version"
    refuses(once, "a version is left out") { two.first(1) }
    refuses(once, "a version is answered twice") { two + [ entry(2, "green dress") ] }
    refuses(once, "another version is named") { two + [ entry(3, "green dress") ] }
    refuses(form, "a photo was not shown") { two({ photos: [ 4 ] }) }
    refuses(form, "a photo is named twice") { two({ photos: [ 1, 1 ] }) }
    refuses(form, "a line was not shown") { two({ lines: [ 1 ] }) }
    refuses(form, "a fact is no answer the question allows") { two({ identified_by: "guess" }) }
    refuses(form, "a certainty is missing") { two({ certainty: nil }) }

    it "gives none where the model refuses" do
      stub_openai(openai_http(openai_refusal))
      expect(read).to have_attributes(result: "refused", lines: {}, why: "the model gave no answer (it refused)")
    end

    it "gives none where the answer is cut off, and does not ask again" do
      stub_openai(openai_http(openai_answer({}).merge("status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" })))
      expect(read).to have_attributes(result: "unusable", lines: {})
      expect(openai_requests.size).to eq(1)
    end

    it "lets an error of the provider through: the step is tried again" do
      stub_openai(openai_http(openai_error, status: 400))
      expect { read }.to raise_error(Ai::ProviderError)
    end
  end

  describe "check 2: every version is known in a photo" do
    unknown = "the photos do not say which version is which"
    refuses("a version is in no photo", "a version is in no photo") { two({}, { photos: [] }) }
    refuses(unknown, "a version is not known") { two({}, { identified_by: "unclear" }) }
    refuses(unknown, "both are the remaining one") { two({ identified_by: "remaining" }, { identified_by: "remaining" }) }
    refuses(unknown, "the words of a bare letter are named as the reason") { two({ identified_by: "words" }) }
    refuses(unknown, "the description is named and no line of it names the version") { two({ identified_by: "description" }) }

    it "takes the remaining one of exactly two whose other is known" do
      expect(ask(two({}, { identified_by: "remaining" })).result).to eq("answered")
    end

    context "with a set beside the two" do
      let(:offered) { [ "A", "B", "Regular" ] }

      refuses(unknown, "the option offers more than the two, so that the remaining photo may show another") { two({}, { identified_by: "remaining" }) }
    end

    context "with three versions" do
      let(:values) { %w[A B C] }

      refuses(unknown, "one of three is the remaining one") { [ *two, entry(3, "green dress", identified_by: "remaining") ] }
      refuses(unknown, "two of three are the remaining ones") { [ *two({}, { identified_by: "remaining" }), entry(3, "green dress", identified_by: "remaining") ] }
    end

    context "with words of its own" do
      let(:values) { [ "A", "B: Sufolaki" ] }

      it "takes the words of a value that has some" do
        expect(ask(two({}, { identified_by: "words" })).result).to eq("answered")
      end
    end

    context "with a description that names a version" do
      let(:description) { "A stunning statue\nVersion B: with the red umbrella and an unusually long sentence" }

      it "takes the description only by a line code finds to name the version" do
        expect(ask(two({}, { identified_by: "description", lines: [ 2 ] })).result).to eq("answered")
        AiResult.delete_all
        expect(ask(two({}, { identified_by: "description", lines: [ 1 ] })).result).to eq("unsure")
      end
    end

    context "with a description whose labelled lines list parts" do
      let(:description) { "A) Figure body\nB) Base\nC) Effect parts" }

      refuses(unknown, "the lines that name the version are a list of parts") { two({}, { identified_by: "description", lines: [ 2 ] }) }
    end
  end

  describe "check 3: sure of every version" do
    unsure = "the model was not sure of what the photos show"
    refuses(unsure, "it chose between two readings of one") { two({}, { certainty: "medium" }) }
    refuses(unsure, "it guessed one") { two({ certainty: "low" }) }
  end

  describe "check 4: the same contents" do
    %w[no unclear].each do |said|
      it "gives none where the versions contain the same: #{said}" do
        expect(ask(two, same_contents: said)).to have_attributes(result: "unsure", lines: {}, why: "the photos do not show versions that contain the same")
      end
    end
  end

  describe "check 5: the words" do
    refuses("the model found nothing that sets every version apart", "one version has no words") { two({}, { sets_apart: nil }) }

    [
      "red dress with very long open hair", "red dress, unbelievably extraordinarily long-sleeved undergarment", "dress number 2", "red dress/open hair", "red dress: open hair",
      "赤いドレス", "red dress 赤い", "<b>red dress</b>", "version b", "b in red", "a red dress", "x", "outfit of Nezuko", "Red Dress", "Tokomaki outfit", "tokomaki in swimwear", "dress of Dokja", "tale dress", "büstenlos", "LED lights",
      "on sale", "free shipping", "Some Shop outfit", "with"
    ].each do |text|
      refuses("the model's words for a version are not usable", "the words are #{text.inspect}") { two({ sets_apart: text }) }
    end

    # Every word of every closed list, and a phrase of the review for each.
    described_class::REFUSED.each do |word|
      refuses("the model's words for a version are not usable", "the words have #{word.inspect}") { two({ sets_apart: "#{word} dress" }) }
    end

    Imports::VariantProposal::SCOPE_WORDS.each do |word|
      refuses("the model's words for a version are not usable", "the words have the tier #{word.inspect}") { two({ sets_apart: "#{word} dress" }) }
    end

    {
      "what one version has and another lacks" => [ "without helmet", "no wings", "without sword", "two swords", "one sword", "includes bust", "statue only", "with extra arm" ],
      "the photo" => [ "on the left", "first photo", "shown behind", "see photos", "standing behind", "looking to the right hand side", "right side" ],
      "no answer" => [ "nothing", "null", "none", "n/a", "unknown", "unclear", "default", "not visible", "not specified", "default pose" ],
      "a price or a grade" => [ "cheap dress", "original outfit", "better face" ],
      "a guess" => [ "red or pink dress", "maybe red dress", "probably sitting", "looks like armour" ],
      "a cut or a pose that is none of the harmless ones" => [ "a-red dress", "standard", "normal look", "regular pose", "one-legged pose", "non-standard pose", "on the left handrail" ]
    }.each do |kind, texts|
      texts.each { |text| refuses("the model's words for a version are not usable", "the words are #{kind}: #{text.inspect}") { two({ sets_apart: text }) } }
    end

    it "refuses the whole answer for one such phrase" do
      expect(ask(two({ sets_apart: "with helmet" }, { sets_apart: "without helmet" }))).to have_attributes(result: "unsure", lines: {})
    end

    {
      "red dress" => "red dress", "red dress, open hair" => "red dress, open hair", "sitting pose" => "sitting pose", "off-shoulder dress" => "off-shoulder dress", "calm look." => "calm look",
      "Red dress" => "red dress", "Crimson gown" => "crimson gown", "blue kimono with belt" => "blue kimono with belt", "with sword" => "with sword",
      "A-line skirt" => "A-line skirt", "a-line skirt" => "a-line skirt", "T-shirt and jeans" => "T-shirt and jeans", "V-neck dress" => "V-neck dress", "one-piece swimsuit" => "one-piece swimsuit",
      "see-through veil" => "see-through veil", "twin tails" => "twin tails", "Standard pose" => "standard pose", "normal face" => "normal face",
      "right hand raised" => "right hand raised", "hands behind her back" => "hands behind her back"
    }.each do |text, line|
      it "takes #{text.inspect}" do
        expect(ask(two({ sets_apart: "green cloak" }, { sets_apart: text }))).to have_attributes(result: "answered", why: nil)
        expect(phrases(read)["B"]).to eq(line)
      end
    end

    it "lets a cut pass that begins with the letter of a version" do
      expect(phrases(ask(two({ sets_apart: "A-line skirt" })))["A"]).to eq("A-line skirt")
    end
  end

  describe "check 6: all different" do
    refuses("two versions would have the same words", "two versions have the same words") { two({}, { sets_apart: "red  dress" }) }
  end

  it "gives none where a photo cannot be had, and lets a changed picture and a refusal of the host through" do
    allow(Ai::ImagePart).to receive(:new).and_wrap_original { |original, **options| original.call(**options) { raise @error } }
    stub_openai(answer(two))

    @error = Http::NotFoundError.new("gone")
    expect(read).to have_attributes(result: "unavailable", lines: {}, why: "a photo could not be had")
    @error = Images::ChangedError.new(create(:product_image, product: product))
    expect { read }.to raise_error(Images::ChangedError)
    @error = Http::BlockedError.new("refused")
    expect { read }.to raise_error(Http::BlockedError)
    expect(openai_requests).to be_empty
  end
end
