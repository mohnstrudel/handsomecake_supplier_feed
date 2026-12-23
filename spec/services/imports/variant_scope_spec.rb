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

  # What the photos may name for a version (#101) rests on photos alone.
  describe "shown" do
    def stated(value, **facts) = version(value, photos: [], identified_by: "unclear", stated: true, **facts)

    it "is every version in a photo and known there, and only where the versions are told" do
      expect(verdict(version(1), version(2)).shown).to be(true)
      expect(verdict(version(1), version(2, identified_by: "remaining")).shown).to be(true)
      expect(verdict(version(1), version(2, base: "scenic", exceeds: [ 1 ])).shown).to be(true)
      expect(verdict(version(1), version(2, certainty: "medium")).shown).to be(false)
    end

    it "is not a version told by the description's lines alone, but one known in its photos by them" do
      expect(described_class.call([ version(1), stated(2) ], description: true)).to have_attributes(kind: :level, shown: false)
      expect(described_class.call([ version(1), stated(2, photos: [ 2 ]) ], description: true)).to have_attributes(kind: :level, shown: false)
      expect(described_class.call([ version(1), stated(2, photos: [ 2 ], identified_by: "description") ], description: true)).to have_attributes(kind: :level, shown: true)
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

  # The supplier's description (owner, 2026-12-21, #96): a version code
  # found stated by a line that names it (check 17) is told where no photo
  # shows it. Everything else of checks 14 to 16 stays.
  describe "a version stated by the description" do
    def stated(value, **facts) = version(value, photos: [], identified_by: "unclear", lines: [ value ], stated: true, **facts)
    def described(*versions) = described_class.call(versions, description: true)

    it "is told where no photo shows it, and so are two of them" do
      expect(described(version(1), stated(2, base: "scenic", backdrop: "yes", exceeds: [ 1 ]))).to have_attributes(kind: :tiers, order: [ 1, 2 ])
      expect(described(stated(1), stated(2, base: "scenic", exceeds: [ 1 ]))).to have_attributes(kind: :tiers, order: [ 1, 2 ])
      expect(described(version(1, identified_by: "unclear", lines: [ 1 ], stated: true), version(2, base: "scenic", exceeds: [ 1 ])).kind).to eq(:tiers)
    end

    it "is identified by the description where code found the line, and only there" do
      expect(described(version(1, identified_by: "description", stated: true), version(2, base: "scenic", exceeds: [ 1 ])).kind).to eq(:tiers)
      expect(described(version(1, identified_by: "description"), version(2, base: "scenic", exceeds: [ 1 ])).reason).to eq("neither the photos nor the description say which version is which")
      expect(verdict(version(1, identified_by: "description", stated: true), version(2, base: "scenic", exceeds: [ 1 ])).reason).to eq("the photos do not say which version is which")
    end

    # The review of #96 (scope_probe.rb): a stated version's photos count
    # only where the model knew them; "remaining" rests only on a version
    # known by a label, its words or the description.
    it "counts the photos of a stated version the model did not know as none: told by its lines alone" do
      unknown_photos = stated(2, photos: [ 1, 2 ], base: "scenic", backdrop: "yes", exceeds: [ 1 ])

      expect(described(stated(1), unknown_photos)).to have_attributes(kind: :tiers, order: [ 1, 2 ])
      expect(described(stated(1), unknown_photos.merge("stated" => false)).reason).to eq("neither the photos nor the description say which version is which")
    end

    it "does not let \"remaining\" rest on a version that is merely stated" do
      remaining = version(2, photos: [ 1, 2 ], identified_by: "remaining", base: "scenic", backdrop: "yes", exceeds: [ 1 ])

      expect(described(stated(1), remaining).reason).to eq("neither the photos nor the description say which version is which")
      %w[label words].each do |known|
        expect(described(version(1, identified_by: known), remaining).kind).to eq(:tiers), known
      end
      expect(described(stated(1, photos: [ 3 ], identified_by: "description"), remaining).kind).to eq(:tiers)
    end

    it "honours no \"stated\" in a call without the description" do
      both = [ stated(1), stated(2, photos: [ 1, 2 ], base: "scenic", backdrop: "yes", exceeds: [ 1 ]) ]

      expect(described_class.call(both, description: true).kind).to eq(:tiers)
      expect(described_class.call(both).reason).to eq("a version is in no photo")
    end

    it "is not told where the model was not sure, or a fact of a stated version is unclear" do
      richer = stated(2, photos: [ 1, 2 ], base: "scenic", backdrop: "yes", exceeds: [ 1 ])

      expect(described(stated(1), richer.merge("certainty" => "medium")).reason).to eq("the model was not sure of what the photos and the description show")
      expect(described(stated(1), richer.merge("backdrop" => "unclear")).reason).to eq("the photos and the description do not show what a version contains")
    end

    it "is not told on the model's word: lines it named that do not name the version state nothing" do
      unstated = version(2, photos: [], identified_by: "unclear", lines: [ 2 ], stated: false, base: "scenic", exceeds: [ 1 ])

      expect(described(version(1), unstated).reason).to eq("a version is in no photo, and no line of the description that names it says what it contains")
      expect(described(version(1), unstated.merge("photos" => [ 2 ])).reason).to eq("neither the photos nor the description say which version is which")
      expect(described(version(1), unstated.merge("stated" => "true")).kind).to eq(:not_told)
    end

    it "still needs every scope fact, a sure model, a strict chain stated in exceeds, and more than lighting" do
      %w[base backdrop extra_figures extra_parts].each do |fact|
        expect(described(version(1), stated(2, fact => "unclear")).reason).to eq("the photos and the description do not show what a version contains"), fact
      end
      expect(described(version(1), stated(2, base: "scenic", exceeds: [ 1 ], certainty: "medium")).reason).to eq("the model was not sure of what the photos and the description show")
      expect(described(version(1), stated(2, base: "scenic")).reason).to eq(
        "the versions are not of strictly increasing scope, or what the photos and the description show and the order the model stated disagree"
      )
      expect(described(version(1), stated(2, lighting: "yes", exceeds: [ 1 ])).kind).to eq(:not_told)
      expect(described(version(1), stated(2, lighting: "yes")).kind).to eq(:level)
    end

    it "gives Exclusive's third step only to a strictly richer third" do
      plain = version(1)
      base = stated(2, base: "scenic", exceeds: [ 1 ])

      expect(described(plain, base, stated(3, base: "scenic", backdrop: "yes", exceeds: [ 1, 2 ])).order).to eq([ 1, 2, 3 ])
      expect(described(plain, base, stated(3, base: "scenic", lighting: "yes", exceeds: [ 1, 2 ])).kind).to eq(:not_told)
    end

    it "counts remaining at most once and only of two, as before" do
      expect(described(version(1, identified_by: "remaining"), version(2, identified_by: "remaining")).kind).to eq(:not_told)
    end

    it "says the photos alone where no description was shown, and takes nothing as stated there" do
      expect(verdict(version(1), version(2, photos: [])).reason).to eq("a version is in no photo")
      expect(verdict(version(1), version(2, photos: [], stated: true, base: "scenic", exceeds: [ 1 ])).reason).to eq("a version is in no photo")
    end
  end
end
