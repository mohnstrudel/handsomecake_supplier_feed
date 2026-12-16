require "rails_helper"

# What the photos say of the versions of one option (owner, 2026-12-15,
# #79): code reads tiers, level or nothing from the model's description of
# each version. Every boundary of the chain.
RSpec.describe Imports::VariantScope do
  # A version as the model describes it: in a photo, named there, a plain
  # base and nothing more, sure of it.
  def version(value, **facts)
    {
      "value" => value, "photos" => [ value ], "identified_by" => "label", "base" => "plain", "backdrop" => "no", "extra_figures" => "no",
      "extra_parts" => "no", "lighting" => "no", "exceeds" => [], "certainty" => "high"
    }.merge(facts.transform_keys(&:to_s))
  end

  def verdict(*versions) = described_class.call(versions)

  describe "tiers" do
    it "are a simpler and a richer version: the richer contains the simpler and adds a scenic base and a backdrop" do
      result = verdict(version(1), version(2, base: "scenic", backdrop: "yes", exceeds: [ 1 ]))

      expect(result).to have_attributes(kind: :tiers, order: [ 1, 2 ])
      expect(result).to be_told
    end

    it "do not take the first value for the plainer one" do
      expect(verdict(version(1, base: "scenic", exceeds: [ 2 ]), version(2)).order).to eq([ 2, 1 ])
    end

    it "count each scope fact: a base, a backdrop, further figures, extra parts" do
      { base: "scenic", backdrop: "yes", extra_figures: "yes", extra_parts: "yes" }.each do |fact, richer|
        expect(verdict(version(1), version(2, fact => richer, exceeds: [ 1 ])).kind).to eq(:tiers), "#{fact} did not count"
      end
      expect(verdict(version(1, base: "none"), version(2, exceeds: [ 1 ])).order).to eq([ 1, 2 ])
    end

    it "are three versions of strictly increasing scope, with exceeds closed over the steps or naming every plainer one" do
      plain = version(1)
      base = version(2, base: "scenic", exceeds: [ 1 ])
      full = version(3, base: "scenic", backdrop: "yes", extra_figures: "yes", exceeds: [ 2 ])

      expect(verdict(full, plain, base)).to have_attributes(kind: :tiers, order: [ 1, 2, 3 ])
      expect(verdict(plain, base, full.merge("exceeds" => [ 1, 2 ]))).to have_attributes(kind: :tiers, order: [ 1, 2, 3 ])
    end

    it "need the facts and the stated order to agree: facts without exceeds, exceeds without facts, or another order are not told" do
      expect(verdict(version(1), version(2, base: "scenic"))).to have_attributes(kind: :not_told, order: [])
      expect(verdict(version(1), version(2, exceeds: [ 1 ])).kind).to eq(:not_told)
      expect(verdict(version(1, exceeds: [ 2 ]), version(2, base: "scenic")).kind).to eq(:not_told)
      expect(verdict(version(1, exceeds: [ 2 ]), version(2, base: "scenic", exceeds: [ 1 ])).kind).to eq(:not_told)
      expect(verdict(version(1), version(2, base: "scenic", exceeds: [ 3 ])).kind).to eq(:not_told)
    end

    it "need every step to be greater in a scope fact and less in none: versions that differ sideways are not told" do
      expect(verdict(version(1, backdrop: "yes"), version(2, base: "scenic", exceeds: [ 1 ])).kind).to eq(:not_told)
    end

    # Lighting is recorded and never counts as more scope by itself.
    it "are not made by lighting" do
      expect(verdict(version(1), version(2, lighting: "yes", exceeds: [ 1 ])).kind).to eq(:not_told)
      expect(verdict(version(1), version(2, lighting: "yes")).kind).to eq(:level)
    end

    it "give no third step where the third version adds only lighting, or equals the second" do
      plain = version(1)
      base = version(2, base: "scenic", exceeds: [ 1 ])

      expect(verdict(plain, base, version(3, base: "scenic", lighting: "yes", exceeds: [ 1, 2 ])).kind).to eq(:not_told)
      expect(verdict(plain, base, version(3, base: "scenic", exceeds: [ 1, 2 ])).kind).to eq(:not_told)
      expect(verdict(plain, base, version(3, base: "scenic", exceeds: [ 1 ])).kind).to eq(:not_told)
    end
  end

  describe "level" do
    it "is every scope fact the same and nothing containing another" do
      expect(verdict(version(1), version(2, lighting: "yes"))).to have_attributes(kind: :level, order: [])
      expect(verdict(version(1, base: "scenic", backdrop: "yes"), version(2, base: "scenic", backdrop: "yes"), version(3, base: "scenic", backdrop: "yes")).kind).to eq(:level)
    end

    it "is not where one version is said to contain another" do
      expect(verdict(version(1), version(2, exceeds: [ 1 ])).kind).to eq(:not_told)
    end
  end

  describe "not told" do
    it "where a version is in no photo" do
      expect(verdict(version(1), version(2, photos: [])).reason).to eq("a version is in no photo")
    end

    it "where the model cannot say which value a photo shows" do
      expect(verdict(version(1), version(2, identified_by: "unclear", base: "scenic", exceeds: [ 1 ])).reason).to eq("the photos do not say which version is which")
      expect(verdict(version(1, identified_by: "remaining"), version(2, identified_by: "remaining")).kind).to eq(:not_told)
      expect(verdict(version(1), version(2, identified_by: "remaining"), version(3, identified_by: "remaining")).kind).to eq(:not_told)
      expect(verdict(version(1), version(2, identified_by: "remaining"), version(3)).kind).to eq(:not_told)
    end

    it "takes the only other version of two as identified" do
      expect(verdict(version(1, identified_by: "words"), version(2, identified_by: "remaining", base: "scenic", exceeds: [ 1 ])).kind).to eq(:tiers)
    end

    it "where a scope fact is unclear, lighting aside" do
      %w[base backdrop extra_figures extra_parts].each do |fact|
        expect(verdict(version(1), version(2, fact => "unclear")).reason).to eq("the photos do not show what a version contains"), fact
      end
      expect(verdict(version(1), version(2, lighting: "unclear")).kind).to eq(:level)
    end

    it "where the model was not sure" do
      %w[medium low].each do |certainty|
        expect(verdict(version(1), version(2, base: "scenic", exceeds: [ 1 ], certainty: certainty)).reason).to eq("the model was not sure of what the photos show")
      end
    end

    it "for one version, or more than three" do
      expect(verdict(version(1)).kind).to eq(:not_told)
      expect(verdict(version(1), version(2), version(3), version(4)).kind).to eq(:not_told)
    end
  end
end
