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

    it "is none with three choices, and the sentence counts them" do
      [ [ "None", "Bust A", "Bust B" ], [ "No DLC", "DLC A", "DLC B" ] ].each do |texts|
        read = extra(*texts)

        expect(read).not_to be_read, texts.inspect
        expect(read.refusal).to eq(
          "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": \"DLC\" offers an extra in 3 choices, " \
          "and the rule reads exactly two, one with it and one without. Set the edition of each variant yourself."
        )
      end
    end

    it "says of an extra in one choice that it is one" do
      expect(pair({ "DLC" => [ "With DLC" ], "Version" => figures }).refusal).to include("\"DLC\" offers an extra in 1 choice, and the rule reads exactly two, one with it and one without.")
    end

    # Exactly two choices are not called "not exactly two": the sentence
    # names the two values that are not read.
    it "is none with two that are there, or with two that are not, and the sentence names the two values" do
      [ [ "Extra bust", "Extra head" ], [ "No", "None" ], [ "No DLC", "Without DLC" ], [ "Bonus head", "Extra sword" ] ].each do |texts|
        read = extra(*texts)

        expect(read).not_to be_read, texts.inspect
        expect(read.refusal).to eq(
          "The options \"DLC\" and \"Version\" were not combined into editions such as \"Regular A\": \"DLC\" offers an extra, but its two values " \
          "(\"#{texts.first}\" and \"#{texts.last}\") are not read as one with it and one without. Set the edition of each variant yourself."
        )
      end
    end

    it "is none where a value says more than that the extra is there or not" do
      [ [ "No extra bust", "Extra bust" ], [ "No", "With LED and DLC" ], [ "No DLC", "Maybe DLC" ], [ "Not", "DLC" ] ].each do |texts|
        expect(extra(*texts)).not_to be_read, texts.inspect
      end
    end

    # The negations after the noun: no, none, without alone, and "not
    # included" (review of #116, 5).
    {
      "DLC: No / DLC: Yes" => [ "DLC: No", "DLC: Yes" ],
      "Bonus: none / Bonus: head" => [ "Bonus: none", "Bonus: head" ],
      "Extra without / Extra bust" => [ "Extra without", "Extra bust" ],
      "DLC not included / DLC included" => [ "DLC not included", "DLC included" ],
      "Add-on not included / With add-on" => [ "Add-on not included", "With add-on" ]
    }.each do |name, (absent, present)|
      it "reads the negation after the noun for #{name}, whatever their order" do
        [ [ absent, present ], [ present, absent ] ].each do |texts|
          read = extra(*texts, name: "Option")

          expect(read).to be_read
          expect([ read.tier_of(absent), read.tier_of(present) ]).to eq(%w[Regular Exclusive])
        end
      end
    end

    # A negation is never read as the extra being there: in a form that is
    # not listed, the two options are not put together.
    it "reads no negation in another place, and no value with \"only\"" do
      [
        [ "No DLC", "DLC only" ], [ "No extra", "Extra head only" ], [ "No DLC", "Only DLC" ], [ "DLC only", "With DLC" ],
        [ "Not DLC", "With DLC" ], [ "DLC not", "With DLC" ], [ "DLC not included yet", "DLC included" ], [ "DLC none included", "With DLC" ],
        [ "Extra head: no", "Extra head" ], [ "DLC without bust", "With DLC" ], [ "No DLC", "DLC not included" ], [ "No DLC", "DLC: No" ],
        [ "No DLC", "Bonus: none" ], [ "Not included", "DLC" ], [ "With DLC", "With no DLC" ], [ "Bonus without head", "Bonus head" ],
        # Beside a value without the extra: a negation in another place is not the extra being there.
        [ "No DLC", "DLC not included yet" ], [ "No DLC", "DLC not" ], [ "No DLC", "Extra without head" ], [ "No DLC", "DLC none included" ], [ "None", "DLC no more" ],
        # "not included" after a noun of the extra, and after nothing else.
        [ "Bust not included", "With DLC" ], [ "Head not included", "DLC head" ]
      ].each do |texts|
        expect(extra(*texts)).not_to be_read, texts.inspect
        expect(extra(*texts.reverse)).not_to be_read, texts.reverse.inspect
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

    # A set consists of the words for one (set, combo, bundle, both), the
    # names and the letters of the other values, what joins them (& + , / ×
    # and x) and the glue (and, of, the), a count that is theirs (both, two,
    # 2, three, 3), and nothing else (review of #116, 1 and 2).
    {
      %w[A B] => [ "Both", "A+B", "A + B", "A & B", "A, B", "A / B", "A × B", "A x B", "A and B", "Set", "Set of two", "Set of 2", "The set of both", "Combo", "Bundle", "Combo ver.",
                   "A+B Set", "C: Set", "C: A+B", "Bundle of A and B" ],
      %w[A B C] => [ "A+B+C", "Set of three", "Set of 3", "A, B and C", "Set", "Combo" ],
      [ "Kim Dokja", "Yoo Joonghyuk" ] => [ "Kim Dokja & Yoo Joonghyuk", "Kim Dokja, Yoo Joonghyuk", "Kim Dokja + Yoo Joonghyuk", "Yoo Joonghyuk and Kim Dokja", "Kim Dokja / Yoo Joonghyuk",
                                            "Kim Dokja x Yoo Joonghyuk", "Kim Dokja & Yoo Joonghyuk Set", "Both" ],
      [ "A: Nami", "B: Robin" ] => [ "C: Nami & Robin", "A+B", "Nami and Robin", "C: Both", "Nami + Robin set" ]
    }.each do |single, sets|
      sets.each do |set|
        it "takes #{set.inspect} for the set of #{single.to_sentence}" do
          read = which(*single, set, name: "Figure")

          expect(read).to be_read, read.refusal
          expect(single.map { |text| read.set?(text) } + [ read.set?(set) ]).to eq([ false ] * single.size + [ true ])
        end
      end
    end

    # What is no set of the others is no further figure either: the listing
    # is a person's, and the sentence says which value and why.
    {
      [ %w[A B], "C + LED" ] => "\"C + LED\" (Figure) is not read as the set of the other values: \"c\" and \"led\" are neither one of them nor a word for a set",
      [ %w[A B], "A + Bonus head" ] => "\"A + Bonus head\" (Figure) is not read as the set of the other values: \"bonus\" and \"head\" are neither one of them nor a word for a set",
      [ [ "A: Kim", "B: Yoo" ], "C: Kim + Sword" ] => "\"C: Kim + Sword\" (Figure) is not read as the set of the other values: \"sword\" is neither one of them nor a word for a set",
      [ %w[A B], "C (18+)" ] => "\"C (18+)\" (Figure) is not read as the set of the other values: \"c\" and \"18\" are neither one of them nor a word for a set",
      [ %w[A B], "C: 18+ Cast off" ] => "\"C: 18+ Cast off\" (Figure) is not read as the set of the other values: \"18\", \"cast\", and \"off\" are neither one of them nor a word for a set",
      [ %w[A B], "Deluxe Set" ] => "\"Deluxe Set\" (Figure) is not read as the set of the other values: \"deluxe\" is neither one of them nor a word for a set",
      [ %w[A B], "A+B with DLC" ] => "\"A+B with DLC\" (Figure) is not read as the set of the other values: \"with\" and \"dlc\" are neither one of them nor a word for a set",
      [ %w[A B], "Set with LED" ] => "\"Set with LED\" (Figure) is not read as the set of the other values: \"with\" and \"led\" are neither one of them nor a word for a set",
      [ %w[A B], "Both figures" ] => "\"Both figures\" (Figure) is not read as the set of the other values: \"figures\" is neither one of them nor a word for a set",
      [ %w[A B], "Set C" ] => "\"Set C\" (Figure) is not read as the set of the other values: \"c\" is neither one of them nor a word for a set",
      [ [ "Kim Dokja", "Yoo Joonghyuk" ], "Kim Dokja & Sword" ] =>
        "\"Kim Dokja & Sword\" (Figure) is not read as the set of the other values: \"sword\" is neither one of them nor a word for a set",
      [ %w[Nami Robin], "Luffy & Zoro" ] => "\"Luffy & Zoro\" (Figure) is not read as the set of the other values: \"luffy\" and \"zoro\" are neither one of them nor a word for a set",
      [ %w[Luffy Zoro Sanji], "Luffy & Zoro" ] => "\"Luffy & Zoro\" (Figure) names only some of the other values",
      [ %w[A B C], "A+B" ] => "\"A+B\" (Figure) names only some of the other values",
      [ %w[A B C], "A+B Set" ] => "\"A+B Set\" (Figure) names only some of the other values",
      [ %w[A B C], "Both" ] => "\"Both\" (Figure) speaks of 2, and 3 other values are offered",
      [ %w[A B C], "Set of two" ] => "\"Set of two\" (Figure) speaks of 2, and 3 other values are offered",
      [ %w[A B C], "Set of 2" ] => "\"Set of 2\" (Figure) speaks of 2, and 3 other values are offered",
      [ %w[A B], "Set of three" ] => "\"Set of three\" (Figure) speaks of 3, and 2 other values are offered",
      [ %w[A B], "Set of 3" ] => "\"Set of 3\" (Figure) speaks of 3, and 2 other values are offered"
    }.each do |(single, value), why|
      it "takes #{value.inspect} beside #{single.to_sentence} neither for the set nor for a figure" do
        read = which(*single, value, name: "Figure")

        expect(read).not_to be_read
        expect(read.refusal).to eq("The options \"DLC\" and \"Figure\" were not combined into editions such as \"Regular A\": #{why}. Set the edition of each variant yourself.")
        expect(read.set?(value)).to be(false)
      end
    end

    # A sign that joins without a word for a set, around names that are no
    # other value.
    it "takes no value that joins and names none of the others" do
      expect(which("A", "B", "+", name: "Figure").refusal).to include("\"+\" (Figure) joins values, but names none of the others")
      expect(which("Tokomaki", "Sufolaki", "&", name: "Figure").refusal).to include("\"&\" (Figure) joins values, but names none of the others")
    end

    # Words for several figures together that are no word for the set
    # (review of #116, 1): a person reads them.
    %w[All Duo Trio Pair Pack Double Triple Twin Twins Couple Together Team Group Full Complete Whole Figures Characters Statues Pieces Pcs].each do |word|
      it "takes no #{word.inspect} for a figure, nor for the set" do
        [ word, "#{word} Tokomaki", "The #{word.downcase}" ].each do |value|
          read = which("A", "B", value, name: "Figure")

          expect(read).not_to be_read, value
          expect(read.refusal).to include("\"#{value}\" (Figure) may be several figures together, and is no word for the set that is read here"), value
        end
      end
    end

    it "takes \"Double Pack\" beside two names for neither" do
      expect(which("Tokomaki", "Sufolaki", "Double Pack", name: "Figure").refusal).to include("\"Double Pack\" (Figure) may be several figures together")
    end

    it "takes no value that names another value and adds to it" do
      {
        [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja Yoo Joonghyuk" ] => "\"Kim Dokja Yoo Joonghyuk\" (Version) names \"Kim Dokja\", another value, and adds to it",
        [ "Kim Dokja", "Kim Dokja Bust" ] => "\"Kim Dokja Bust\" (Version) names \"Kim Dokja\", another value, and adds to it",
        [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja - Yoo Joonghyuk" ] => "\"Kim Dokja - Yoo Joonghyuk\" (Version) names \"Kim Dokja\", another value, and adds to it",
        [ "Sword Kim Dokja", "Kim Dokja" ] => "\"Sword Kim Dokja\" (Version) names \"Kim Dokja\", another value, and adds to it"
      }.each do |texts, why|
        expect(which(*texts).refusal).to include(why), texts.inspect
      end
      expect(which("Kim Dokja", "Dokja Kim", name: "Figure")).to be_read
    end

    it "says what is true of an option that words a tier for some values only, or the same tier twice" do
      # "DX" is the supplier's short word, which code does not read as an entry.
      expect(pair({ "Version" => %w[Normal DX EX], "Figure" => %w[A B] }).why).to eq(
        "\"Version\" says how rich a version is, but \"DX\" is not read as Regular, Deluxe or Exclusive"
      )
      expect(pair({ "Version" => [ "Regular", "Limited run", "Gold" ], "Figure" => %w[A B] }).why).to eq(
        "\"Version\" says how rich a version is, but \"Limited run\" and \"Gold\" are not read as Regular, Deluxe or Exclusive"
      )
      expect(pair({ "Version" => %w[Exclusive EX], "Figure" => %w[A B] }).why).to eq(
        "\"Version\" says how rich a version is, but two of its values (\"Exclusive\" and \"EX\") are read as the same"
      )
      expect(pair({ "LED" => [ "No LED", "With LED" ], "Figure" => %w[A B] }).why).to start_with("neither says how rich a version is")
    end

    it "takes no two values that are the same name after the filler words" do
      expect(which("Kim Dokja", "Kim Dokja ver.").refusal).to include("\"Kim Dokja\" (Version) and \"Kim Dokja ver.\" are the same name.")
      expect(which("Tokomaki", "Sufolaki", "tokomaki", name: "Figure").refusal).to include("\"Tokomaki\" (Figure) and \"tokomaki\" are the same name.")
    end

    # Whether the reason is worth reading wherever the listing waits: where
    # the option offers figures but for a value that is not read; not where
    # its values are entries of the shop, or nothing shows them to be figures.
    it "says that the option was nearly read for a set that is none, a word for several, a value with more than a figure, or letters beside names" do
      [
        [ "A", "B", "C + LED" ], [ "A", "B", "All" ], [ "Kim Dokja", "Kim Dokja Bust" ], [ "A", "B without base" ], [ "Tokomaki", "A: Sufolaki" ], [ "A: Nami", "A: Robin" ],
        [ "A", "B", "Both", "Bundle" ], [ "Kim Dokja", "Kim Dokja ver." ]
      ].each do |texts|
        expect(which(*texts, name: "Figure")).to be_near, texts.inspect
      end
      [ %w[Red Blue], %w[Naughty A], [ "EX A", "B" ], %w[A Both], %w[A] ].each do |texts|
        expect(which(*texts, name: "Figure")).not_to be_near, texts.inspect
      end
      expect(which("Tokomaki", "Sufolaki", name: "Pose")).not_to be_near
      expect(which("A", "B", "Both")).not_to be_near
      expect(pair({ "DLC" => [ "No", "Extra bust" ], "Edition" => %w[Regular EX] })).not_to be_near
    end

    it "takes no value that says what it comes with or without" do
      [ "B without base", "With sword", "B only", "Yes", "Not B", "No", "None" ].each do |text|
        expect(which("A", text, name: "Figure").refusal).to include("\"#{text}\" (Figure) says what it comes with or without, which is not read here"), text
      end
    end

    # "C.C.", "D.Va", "K-On" are names: a letter is a label only before a
    # colon or a bracket, or before a full stop or a hyphen with a space
    # after it (review of #116, 6d).
    it "reads the supplier's label in its forms, and a name that begins with a letter and a sign as a name" do
      labelled = [ "A: Kim", "B) Yoo", "C - Third", "D. Fourth", "E – Fifth", "F — Sixth", "g: Seventh", "H:Eighth", "I . Ninth" ]
      read = which(*labelled, name: "Figure")

      expect(read).to be_read
      expect(labelled.map { |text| read.letter(text) }).to eq(%w[A B C D E F G H I])

      names = [ "C.C.", "D.Va", "K-On", "A-Train", "L.Lawliet", "E.T", "Mr. X", "J -Tenth" ]
      plain = which(*names, name: "Character")
      expect(plain).to be_read
      expect(names.map { |text| plain.letter(text) }).to eq([ nil ] * names.size)
    end

    it "takes letters from every value or from none: a letter beside names is a person's to read" do
      {
        [ "Tokomaki", "A: Sufolaki" ] =>
          "\"A: Sufolaki\" (Figure) is or begins with a single letter and \"Tokomaki\" does not: whether that is the supplier's lettering or part of a name cannot be told",
        %w[L Light] => "\"L\" (Figure) is or begins with a single letter and \"Light\" does not: whether that is the supplier's lettering or part of a name cannot be told",
        [ "A", "B", "C.C.", "Lelouch" ] =>
          "\"A\" and \"B\" (Figure) are or begin with a single letter and \"C.C.\" and \"Lelouch\" do not: whether that is the supplier's lettering or part of a name cannot be told",
        [ "A: Nami", "A: Robin" ] => "\"A: Nami\" and \"A: Robin\" (Figure) state the same letter",
        [ "A", "Version A", "B" ] => "\"A\" and \"Version A\" (Figure) state the same letter"
      }.each do |texts, why|
        read = which(*texts, name: "Figure")

        expect(read).not_to be_read, texts.inspect
        expect(read.refusal).to eq("The options \"DLC\" and \"Figure\" were not combined into editions such as \"Regular A\": #{why}. Set the edition of each variant yourself.")
      end
      expect(which("L", "N", name: "Character")).to be_read
    end

    it "takes no option with two sets, or with one value beside the set" do
      expect(which("A", "B", "Both", "Bundle").refusal).to include("\"Version\" has more than one value for a set (\"Both\" and \"Bundle\")")
      expect(which("A", "Both").refusal).to include("\"Version\" offers fewer than two figures or versions beside the set.")
      expect(which("A").refusal).to include("\"Version\" offers fewer than two figures or versions. Set the edition")
      expect(which("A", "A+B", "A & B").refusal).to include("\"Version\" offers fewer than two figures or versions beside the set.")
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
