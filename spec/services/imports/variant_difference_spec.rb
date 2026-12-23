require "rails_helper"

# What the photos may name for versions of the same scope (owner,
# 2026-12-21, #101): the shop's entry that sets each apart, or colours.
# One example per clause of checks 18 to 21.
RSpec.describe Imports::VariantDifference do
  before do
    store_shop_values(
      editions: [ "A", "B", "C", "A+B", "Combo", "Combo (both)", "Regular", "Regular A", "Deluxe", "Exclusive", "Ex", "Naughty", "Bikini", "Limited", "With LED", "No LED" ],
      colours: [ "Red", "Blue", "Gray", "Grey", "Combo (both)" ], scales: [ "1:6" ]
    )
  end

  let(:values) { Imports::ShopValues.new }
  let(:labels) { { 1 => "A", 2 => "B", 3 => "C" } }

  # A version as the task hands it on: a plain base, shown and named in its
  # own photo, the model sure; what it differs in is given.
  def version(value, **facts)
    {
      "value" => value, "photos" => [ value ], "identified_by" => "label", "base" => "plain", "backdrop" => "no", "extra_figures" => "no", "extra_parts" => "no",
      "lighting" => "no", "exceeds" => [], "certainty" => "high", "stated" => false, "colour_only" => "no", "colour" => nil, "edition" => nil
    }.merge(facts.transform_keys(&:to_s))
  end

  def named(value, edition, **facts) = version(value, edition: edition, **facts)
  def coloured(value, colour, **facts) = version(value, colour_only: "yes", colour: colour, **facts)

  def finding(*versions, description: false, **options)
    described_class.call(versions, verdict: Imports::VariantScope.call(versions, description: description), values: values, labels: labels, **options)
  end

  describe "an entry of the shop's editions (checks 18 to 20)" do
    it "stands where every version of the same scope has one, all different, under the entry's own name" do
      result = finding(named(1, "naughty"), named(2, "Bikini"))

      expect(result).to have_attributes(editions: { 1 => "Naughty", 2 => "Bikini" }, colours: nil, unused: [])
      expect(finding(named(1, "Naughty"), named(2, "Bikini"), named(3, "Limited")).editions.values).to eq(%w[Naughty Bikini Limited])
    end

    it "is no name of a scope, no letter, no lettered or joining entry, no Combo, and an entry of the shop that is offered" do
      [ "Regular", "Standard", "Deluxe", "Exclusive", "EX", "C", "Regular A", "A+B", "Combo", "Combo (both)", "Sparkly" ].each do |name|
        result = finding(named(1, name), named(2, "Bikini"))

        expect(result.editions).to be_nil, name
        expect(result.unused.sole).to eq("the photos name #{name} for \"A\" and Bikini for \"B\": not used (not every version has an entry of the shop that may name it)")
      end
    end

    it "is not used for versions of increasing scope" do
      expect(finding(named(1, "Naughty"), named(2, "Bikini", base: "scenic", exceeds: [ 1 ])).editions).to be_nil
    end

    it "is not used where the versions are not told apart: not identified, not sure, a fact unclear" do
      [ { identified_by: "unclear" }, { certainty: "medium" }, { backdrop: "unclear" }, { photos: [] } ].each do |doubt|
        result = finding(named(1, "Naughty"), named(2, "Bikini", **doubt))
        expect(result.editions).to be_nil, doubt.inspect
        expect(result.unused.sole).to end_with("not used (the photos did not tell the versions apart)"), doubt.inspect
      end
    end

    it "is not used where a version is told by the description alone" do
      told = named(2, "Bikini", photos: [], identified_by: "unclear", stated: true)

      expect(Imports::VariantScope.call([ version(1), told ], description: true)).to be_level
      expect(finding(named(1, "Naughty"), told, description: true).editions).to be_nil
    end

    it "is used for all versions or for none" do
      result = finding(named(1, "Naughty"), version(2))

      expect(result.editions).to be_nil
      expect(result.unused.sole).to start_with("the photos name Naughty for \"A\" and nothing for \"B\": not used")
    end

    it "is not the same for two versions" do
      expect(finding(named(1, "Naughty"), named(2, "naughty")).editions).to be_nil
    end

    it "is With LED only for a version that is lit, and No LED only for one that is not" do
      expect(finding(named(1, "No LED"), named(2, "With LED", lighting: "yes")).editions).to eq(1 => "No LED", 2 => "With LED")
      expect(finding(named(1, "No LED"), named(2, "With LED")).editions).to be_nil
      expect(finding(named(1, "No LED", lighting: "unclear"), named(2, "With LED", lighting: "yes")).editions).to be_nil
    end

    it "is not used where a version is said to differ in colour only" do
      expect(finding(named(1, "Naughty", colour_only: "yes"), named(2, "Bikini"))).to have_attributes(editions: nil, colours: nil)
    end

    it "gives way to the words: a version they name keeps its edition, and the others get another one" do
      expect(finding(named(1, "Bikini"), version(2), own: { 2 => "Naughty" }).editions).to eq(1 => "Bikini")
      expect(finding(named(1, "Naughty"), named(2, "Bikini"), own: { 1 => "Limited" }).editions).to eq(2 => "Bikini")
      expect(finding(named(1, "Naughty"), version(2), own: { 2 => "Naughty" }).editions).to be_nil
      expect(finding(named(1, "Naughty"), named(2, "Bikini"), own: { 1 => "Limited", 2 => "Naughty" }).editions).to be_nil
    end
  end

  describe "colours (check 21)" do
    it "stand where every version of the same scope differs in colour only, each another colour of the shop" do
      expect(finding(coloured(1, "red"), coloured(2, "Blue"))).to have_attributes(editions: nil, colours: { 1 => "Red", 2 => "Blue" }, unused: [])
    end

    it "are not used where one version does not differ in colour only, or the lighting differs" do
      [ [ coloured(1, "Red"), version(2, colour: "Blue") ], [ coloured(1, "Red"), coloured(2, "Blue", lighting: "yes") ] ].each do |versions|
        result = finding(*versions)

        expect(result.colours).to be_nil
        expect(result.unused.sole).to eq("the colours Red (\"A\"), Blue (\"B\") were not used: the photos do not show that the versions differ in colour only")
      end
    end

    it "are not used where a version has none, one the shop lacks, or Combo (both)" do
      [ nil, "Teal", "Combo (both)" ].each { |colour| expect(finding(coloured(1, "Red"), coloured(2, colour)).colours).to be_nil, colour.inspect }
    end

    it "are not used where two versions have the same, however it is spelled" do
      expect(finding(coloured(1, "Red"), coloured(2, "red")).colours).to be_nil
      expect(finding(coloured(1, "Gray"), coloured(2, "Grey")).colours).to be_nil
    end

    it "are not used for versions that are not shown, or not of the same scope" do
      expect(finding(coloured(1, "Red"), coloured(2, "Blue", photos: [], stated: true), description: true).colours).to be_nil
      expect(finding(coloured(1, "Red"), coloured(2, "Blue", base: "scenic", exceeds: [ 1 ])).colours).to be_nil
    end

    it "are not used beside an edition, from the photos or from the words" do
      expect(finding(coloured(1, "Red", edition: "Naughty"), coloured(2, "Blue")).colours).to be_nil
      expect(finding(coloured(1, "Red"), coloured(2, "Blue"), own: { 2 => "Naughty" }).colours).to be_nil
    end

    it "are not used where the words were read with another colour, and are where they were read with the same" do
      expect(finding(coloured(1, "Red"), coloured(2, "Blue"), colours: { 1 => "Blue", 2 => nil }).colours).to be_nil
      expect(finding(coloured(1, "Red"), coloured(2, "Blue"), colours: { 1 => "Red", 2 => nil }).colours).to eq(1 => "Red", 2 => "Blue")
    end
  end

  it "says nothing of versions the photos name nothing for" do
    expect(finding(version(1), version(2))).to have_attributes(editions: nil, colours: nil, unused: [])
  end
end
