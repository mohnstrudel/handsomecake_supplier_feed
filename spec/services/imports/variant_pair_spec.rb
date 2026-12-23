require "rails_helper"

# Two options that both give an edition, read by code as a tier and a
# which-one (owner, 2026-12-23, #116; docs/IMPORT.md, "Two options that both
# give an edition"). The lists are closed: every word has its example here,
# and so has every near miss that must stay a person's.
RSpec.describe Imports::VariantPair do
  let(:title) { "【PRE-ORDER】Utopia Studio 1:6 Kim Dokja & Yoo Joonghyuk" }
  let(:figures) { [ "Kim Dokja", "Yoo Joonghyuk", "Both" ] }
  let(:values) { Imports::ShopValues.new }

  before do
    store_shop_values(
      editions: [ "A", "B", "Combo", "Regular", "Deluxe", "Exclusive", "Regular A", "Exclusive A", "Naughty", "With LED", "No LED", "With DLC", "No DLC" ],
      colours: %w[Red Blue], scales: %w[1:6 1:4]
    )
  end

  def pair(options, title: self.title) = described_class.new(options: options, title: title, values: values)
  def extra(*texts, name: "DLC") = pair({ name => texts, "Version" => figures })
  def which(*texts, name: "Version", **options) = pair({ "DLC" => [ "No", "Extra Kim Dokja Bust" ], name => texts }, **options)

  describe "the issue's listing" do
    subject(:read) { pair({ "DLC" => [ "No", "Extra Kim Dokja Bust" ], "Version" => figures }) }

    it "reads the extra as the tier and the figures as the which-one" do
      expect(read).to be_read
      expect([ read.tier, read.which ]).to eq(%w[DLC Version])
      expect(read.refusal).to be_nil
      expect([ read.tier_of("No"), read.tier_of("Extra Kim Dokja Bust") ]).to eq(%w[Regular Exclusive])
      expect(figures.map { |text| read.set?(text) }).to eq([ false, false, true ])
      expect(figures.map { |text| read.letter(text) }).to eq([ nil, nil, nil ])
    end

    it "does not depend on the order of the options or of the values" do
      turned = pair({ "Version" => figures.reverse, "DLC" => [ "Extra Kim Dokja Bust", "No" ] })

      expect([ turned.tier, turned.which ]).to eq(%w[DLC Version])
      expect([ turned.tier_of("No"), turned.tier_of("Extra Kim Dokja Bust") ]).to eq(%w[Regular Exclusive])
    end
  end

  describe "the names" do
    it "puts a tier and a letter together, and names the set of a tier as the shop may have it" do
      expect(%w[Regular Deluxe Exclusive].map { |tier| described_class.names(tier, letter: "B") }).to eq([ [ "Regular B" ], [ "Deluxe B" ], [ "Exclusive B" ] ])
      expect(described_class.names("Regular", letter: nil)).to eq([ "Combo" ])
      expect(described_class.names("Exclusive", letter: nil)).to eq([ "Exclusive Combo", "Combo (Exclusive)" ])
      expect(described_class.names("Deluxe", letter: nil)).to eq([ "Deluxe Combo", "Combo (Deluxe)" ])
    end

    it "knows its own names again, and the letter of one" do
      keys = described_class.own_keys

      [ "Regular A", "exclusive z", "Deluxe-C", "Combo", "Exclusive Combo", "Combo (Exclusive)", "Deluxe Combo", "Combo (Deluxe)" ].each do |name|
        expect(keys).to include(Shopify::References.key(name)), name
      end
      [ "A", "Regular", "Exclusive", "Combo (both)", "A+B", "Limited A", "Regular Combo", "Naughty" ].each do |name|
        expect(keys).not_to include(Shopify::References.key(name)), name
      end
      expect([ "Regular A", "Exclusive B", "deluxe c", "Combo", "Exclusive Combo", "A", "Regular", nil ].map { |name| described_class.letter_of(name) }).to eq([ "A", "B", "C", nil, nil, nil, nil, nil ])
    end
  end

  describe "a tier the supplier words" do
    {
      "Regular and Exclusive" => [ %w[Regular Exclusive], %w[Regular Exclusive] ],
      "Regular and EX" => [ %w[Regular EX], %w[Regular Exclusive] ],
      "Standard and Deluxe" => [ %w[Standard Deluxe], %w[Regular Deluxe] ],
      "Normal, Deluxe and Exclusive" => [ %w[Normal Deluxe Exclusive], %w[Regular Deluxe Exclusive] ],
      "the filler words" => [ [ "Regular ver.", "EX version" ], %w[Regular Exclusive] ],
      "a supplier's letter before them" => [ [ "A: Regular", "B: Deluxe" ], %w[Regular Deluxe] ]
    }.each do |name, (texts, tiers)|
      it "is read for #{name}" do
        read = pair({ "Edition" => texts, "Version" => figures })

        expect(read).to be_read
        expect(read.tier).to eq("Edition")
        expect(texts.map { |text| read.tier_of(text) }).to eq(tiers)
      end
    end

    it "is none with one value, with two that are the same tier, or with a value that is no tier" do
      [ %w[Regular], %w[Regular Standard], %w[Regular Naughty], [ "Regular", "EX with bonus" ], %w[Regular Tokomaki] ].each do |texts|
        expect(pair({ "Edition" => texts, "Version" => figures })).not_to be_read, texts.inspect
      end
    end
  end

  describe "an extra that is there or not" do
    # The nouns: dlc, extra, bonus, addon (also "add-on", "add on").
    # Without it: no, none, without. With it: a noun first, "with" and a
    # noun, or "yes".
    {
      "No / Extra … bust" => [ "No", "Extra Kim Dokja Bust" ],
      "No DLC / With DLC" => [ "No DLC", "With DLC" ],
      "None / DLC" => %w[None DLC],
      "Without bonus / Bonus head" => [ "Without bonus", "Bonus head" ],
      "No extra / With extra parts" => [ "No extra", "With extra parts" ],
      "No add-on / With add-on" => [ "No add-on", "With add-on" ],
      "None / Add on: bust" => [ "None", "Add on: bust" ],
      "No addon / Addon bust" => [ "No addon", "Addon bust" ],
      "Without / With bonus" => [ "Without", "With bonus" ],
      "No DLC ver. / DLC version" => [ "No DLC ver.", "DLC version" ]
    }.each do |name, (absent, present)|
      it "is read for #{name}, whatever their order" do
        [ [ absent, present ], [ present, absent ] ].each do |texts|
          read = extra(*texts, name: "Option")

          expect(read).to be_read
          expect(read.tier).to eq("Option")
          expect([ read.tier_of(absent), read.tier_of(present) ]).to eq(%w[Regular Exclusive])
        end
      end
    end

    it "takes a bare No, None, Without or Yes only where the option's name is a noun of the extra, or the other value names one" do
      [ %w[DLC], %w[Extra], %w[Bonus], [ "Add-on" ], [ "Add on" ], %w[Addon], [ "DLC version" ] ].each do |(name)|
        %w[No None Without].each do |absent|
          read = extra(absent, "Yes", name: name)
          expect(read).to be_read, "#{name}: #{absent}"
          expect([ read.tier_of(absent), read.tier_of("Yes") ]).to eq(%w[Regular Exclusive])
        end
      end

      expect(extra("No", "Yes", name: "LED")).not_to be_read
      expect(extra("No", "Yes", name: "Base")).not_to be_read
      expect(extra("None", "Yes", name: "DLC and LED")).not_to be_read
      expect(extra("Yes", "With DLC", name: "Option")).not_to be_read
    end

    it "is none for With LED / No LED: no noun of the list" do
      read = extra("No LED", "With LED", name: "LED")

      expect(read).not_to be_read
      expect(read.refusal).to eq(
        "The options \"LED\" and \"Version\" were not combined into editions such as \"Regular A\": neither says how rich a version is " \
        "(Regular, Deluxe or Exclusive, or an extra that is there or not). Set the edition of each variant yourself."
      )
    end

    it "is none with three choices, with two that are there, or with two that are not" do
      [ [ "None", "Bust A", "Bust B" ], [ "No DLC", "DLC A", "DLC B" ], [ "Extra bust", "Extra head" ], [ "No", "None" ], [ "No DLC", "Without DLC" ] ].each do |texts|
        read = extra(*texts)

        expect(read).not_to be_read, texts.inspect
        expect(read.refusal).to eq(
          "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": \"DLC\" offers an extra, but not in exactly two choices, " \
          "one with it and one without. Set the edition of each variant yourself."
        )
      end
    end

    it "is none where a value says more than that the extra is there or not" do
      [ [ "No extra bust", "Extra bust" ], [ "No", "With LED and DLC" ], [ "No DLC", "Maybe DLC" ], [ "Not", "DLC" ] ].each do |texts|
        expect(extra(*texts)).not_to be_read, texts.inspect
      end
    end
  end

  describe "the option that says which one" do
    it "takes a value by its letter: bare after the filler words, or as the supplier's label" do
      read = which("A", "Version B", "C: Kim Dokja", "D) the other one", title: "Some Studio 1:6 Pair")

      expect(read).to be_read
      expect([ "A", "Version B", "C: Kim Dokja", "D) the other one" ].map { |text| read.letter(text) }).to eq(%w[A B C D])
    end

    it "takes a value every word of which stands in the title, side by side and in its order" do
      expect(which("Kim Dokja", "Yoo Joonghyuk")).to be_read
      expect(which("Kim Dokja", "Yoo Joonghyuk ver.")).to be_read
      expect(which("Kim Dokja", "Joonghyuk Yoo")).not_to be_read
      expect(which("Kim Dokja", "Kim Joonghyuk")).not_to be_read
      expect(which("Kim Dokja", "Yoo")).to be_read
      # A number of the title is no name.
      expect(which("1", "6")).not_to be_read
    end

    %w[Figure Figures Character Characters].each do |name|
      it "takes any names where the option is called #{name}" do
        read = which("Tokomaki", "Sufolaki", "Both", name: name)

        expect(read).to be_read
        expect(read.which).to eq(name)
      end
    end

    it "takes no names without that evidence, and says which" do
      read = which("Kim Dokja", "Tokomaki", "Sufolaki")

      expect(read).not_to be_read
      expect(read.refusal).to eq(
        "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": nothing shows that \"Tokomaki\" and \"Sufolaki\" (Version) " \
        "are figures or versions of equal standing: no letter, not in the listing's title, and the option is not called Figure or Character. " \
        "Set the edition of each variant yourself."
      )
      expect(which("Kim Dokja", "Tokomaki").refusal).to include("nothing shows that \"Tokomaki\" (Version) is one of several figures or versions of equal standing")
      expect(which("Tokomaki", "Sufolaki", name: "Figure scale")).not_to be_read
    end

    # The words of a set: "+", set, combo, bundle, both; and the shop's Combo by its name.
    [ "Both", "Kim Dokja + Yoo Joonghyuk", "A+B", "Set of two", "Combo", "Bundle", "Combo ver." ].each do |set|
      it "takes #{set.inspect} for the set of the others" do
        read = which("A", "B", set)

        expect(read).to be_read
        expect([ read.set?("A"), read.set?(set) ]).to eq([ false, true ])
      end
    end

    it "takes no option with two sets, or with one value beside the set" do
      expect(which("A", "B", "Both", "Bundle").refusal).to include("\"Version\" has more than one value for a set (\"Both\" and \"Bundle\")")
      expect(which("A", "Both").refusal).to include("\"Version\" offers fewer than two figures or versions beside the set.")
      expect(which("A").refusal).to include("\"Version\" offers fewer than two figures or versions. Set the edition")
    end

    it "takes no value that is an edition or a colour of the shop, or that names a tier or an extra itself" do
      expect(which("Naughty", "A").refusal).to include("\"Naughty\" (Version) is itself an edition of the shop")
      expect(which("With LED", "No LED").refusal).to include("\"With LED\" (Version) is itself an edition of the shop")
      expect(which("Red", "Blue", name: "Figure").refusal).to include("\"Red\" (Figure) is a colour of the shop")
      [ "EX A", "A (Regular)", "B Deluxe", "DX B", "Reg A", "Standard B", "Normal A", "A with DLC", "B bonus", "Extra A", "A add-on" ].each do |text|
        expect(which(text, "B", name: "Figure").refusal).to include("\"#{text}\" (Figure) itself says how rich a version is"), text
      end
    end
  end

  describe "what stays a person's" do
    it "is two tiers: the supplier words Regular and EX and also offers an extra" do
      read = pair({ "DLC" => [ "No", "Extra bust" ], "Edition" => %w[Regular EX] })

      expect(read).not_to be_read
      expect(read.refusal).to eq(
        "The options \"DLC\" and \"Edition\" were not combined into editions such as \"Regular A\": both say how rich a version is " \
        "(Regular, Deluxe or Exclusive, or an extra that is there or not), and none says which figure or version it is. Set the edition of each variant yourself."
      )
    end

    it "is two options of which neither is a tier" do
      expect(pair({ "Pose" => %w[A B], "Version" => figures }).refusal).to include("neither says how rich a version is")
    end

    it "is three options, a colour option beside the two among them" do
      read = pair({ "DLC" => [ "No", "Extra bust" ], "Version" => figures, "Colour" => %w[Red Blue] })

      expect(read).not_to be_read
      expect(read.refusal).to eq(
        "The options \"DLC\", \"Version\", and \"Colour\" were not combined into editions such as \"Regular A\": that is done for exactly two options, " \
        "and here 3 have values to read. Set the edition of each variant yourself."
      )
    end

    it "is nothing to speak of for one option, or none" do
      [ {}, { "Version" => figures }, { "DLC" => [ "No DLC", "With DLC" ] } ].each do |options|
        read = pair(options)

        expect(read).not_to be_read
        expect(read.refusal).to be_nil
      end
    end
  end
end
