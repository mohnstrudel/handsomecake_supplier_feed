require "rails_helper"

# What the letters of a product's variants stand for, as the description
# says it (owner, 2026-12-23, #117): lines by code from the supplier's
# words, never a name that is invented. The rule is pure: variants in,
# lines out.
RSpec.describe Imports::VersionLines do
  # variants: [ [ edition, { option => value } ] ], the active ones; lines:
  # the supplier's description; offered: values of "Version" of variants
  # the listing has and the import leaves out.
  def rule(variants, lines = [], boilerplate: [], offered: [], supplier: [ "Fanatic Anime Store", "fnc" ])
    built = variants.each_with_index.map { |(edition, options), index| described_class::Variant.new(variant_key: "v#{index}", edition: edition, options: options) }
    described_class.new(
      variants: built, description: Imports::ListingDescription.new(lines.join("\n"), boilerplate: boilerplate),
      offered: built.map(&:options) + offered.map { |value| { "Version" => value } }, supplier: supplier
    )
  end

  def texts(rule) = rule.lines.to_h { |line| [ line.label, line.text ] }
  def versions(*values, option: "Version") = values.each_with_index.map { |value, index| [ ("A".ord + index).chr, { option => value } ] }

  describe "the letters" do
    it "are the letters the editions are or carry, each once and sorted" do
      found = rule([ [ "Regular B", {} ], [ "Exclusive A", {} ], [ "Regular A", {} ], [ "Exclusive B", {} ], [ "Combo", {} ], [ "Combo (Exclusive)", {} ] ])

      expect(found.letters).to eq(%w[A B])
      expect(found.labels).to eq(%w[A B Combo Exclusive])
    end

    it "are none where no edition holds one: nothing is explained, a set neither" do
      found = rule([ [ "Regular", { "Version" => "Regular" } ], [ "Deluxe", { "Version" => "Deluxe" } ], [ "Combo", { "Version" => "Both" } ], [ nil, {} ] ])

      expect(found.letters).to be_empty
      expect(found.labels).to be_empty
      expect(found.lines).to be_empty
      expect(found.missing).to be_empty
    end

    {
      "A" => "A", "Z" => "Z", "Regular A" => "A", "Exclusive  B" => "B", "Combo (Exclusive)" => nil, "Combo" => nil, "Regular" => nil, "a" => nil, "AB" => nil,
      "A+B" => nil, "RegularA" => nil, "" => nil, nil => nil
    }.each do |edition, letter|
      it "reads #{letter.inspect} in the edition #{edition.inspect}" do
        expect(described_class.letter_of(edition)).to eq(letter)
      end
    end

    it "takes an edition named after the shop's Combo for a set, and no other" do
      expect([ "Combo", "combo", "Combo (both)", "Combo (Exclusive)" ].map { |edition| described_class.set?(edition) }).to all(be(true))
      expect([ "A+B", "Combination", "Regular", "The Combo", nil ].map { |edition| described_class.set?(edition) }).to all(be(false))
    end
  end

  describe "the option that tells the letters apart" do
    it "is the one option where every letter has one value and no two letters share one" do
      found = rule([
        [ "Regular A", { "DLC" => "No", "Figure" => "Tokomaki" } ], [ "Exclusive A", { "DLC" => "Extra bust", "Figure" => "Tokomaki" } ],
        [ "Regular B", { "DLC" => "No", "Figure" => "Sufolaki" } ], [ "Exclusive B", { "DLC" => "Extra bust", "Figure" => "Sufolaki" } ],
        [ "Combo", { "DLC" => "No", "Figure" => "Both" } ], [ "Combo (Exclusive)", { "DLC" => "Extra bust", "Figure" => "Both" } ]
      ])

      expect(found.option).to eq("Figure")
      expect(found.values).to eq("A" => "Tokomaki", "B" => "Sufolaki")
      expect(texts(found)).to eq("A" => "Tokomaki", "B" => "Sufolaki", "Combo" => "A and B")
      expect(found.lines.map(&:source)).to eq(%w[option option letters])
      expect(found.lines.map(&:origin)).to eq(%w[supplier supplier derived])
      expect(found.lines.first.details).to eq("option" => "Figure", "value" => "Tokomaki")
      expect(found.missing).to be_empty
    end

    it "is none where a letter has two values of every option: no line, every letter is missing" do
      found = rule([ [ "A", { "Version" => "Tokomaki" } ], [ "A", { "Version" => "Sufolaki" } ], [ "B", { "Version" => "Other" } ] ])

      expect(found.option).to be_nil
      expect(found.lines).to be_empty
      expect(found.missing).to eq(%w[A B])
    end

    it "is none where two letters share a value" do
      found = rule([ [ "A", { "Version" => "Tokomaki" } ], [ "B", { "Version" => "Tokomaki" } ] ])

      expect(found.option).to be_nil
      expect(found.missing).to eq(%w[A B])
    end

    it "is none where a letter's variant has no value of the option" do
      expect(rule([ [ "A", { "Version" => "Tokomaki" } ], [ "B", {} ] ]).option).to be_nil
      expect(rule([ [ "A", { "Version" => "Tokomaki" } ], [ "B", { "Version" => " " } ] ]).option).to be_nil
    end

    it "takes a value for the same whatever its spaces, and a variant of a letter without a value of its own for none" do
      found = rule([
        [ "Regular A", { "Figure" => "Kim  Dokja" } ], [ "Exclusive A", { "Figure" => " Kim Dokja " } ], [ "Regular B", { "Figure" => "Yoo Joonghyuk" } ],
        [ "Exclusive B", {} ], [ "Combo", { "Figure" => "Both " } ], [ "Combo (Exclusive)", { "Figure" => " Both" } ]
      ])

      expect(found.option).to eq("Figure")
      expect(found.values).to eq("A" => "Kim Dokja", "B" => "Yoo Joonghyuk")
      expect(found.offered).to eq([ "Both", "Kim Dokja", "Yoo Joonghyuk" ])
      expect(texts(found)).to eq("A" => "Kim Dokja", "B" => "Yoo Joonghyuk", "Combo" => "A and B")
    end

    it "is none where two options tell them apart alike: nothing says which names the figure" do
      found = rule([ [ "A", { "Figure" => "Tokomaki", "Pose" => "Standing" } ], [ "B", { "Figure" => "Sufolaki", "Pose" => "Sitting" } ] ])

      expect(found.option).to be_nil
      expect(found.lines).to be_empty
    end

    it "does not look at the variants that hold no letter" do
      found = rule([ [ "A", { "Version" => "Tokomaki" } ], [ "B", { "Version" => "Sufolaki" } ], [ "Regular", { "Version" => "Tokomaki" } ] ])

      expect(found.option).to eq("Version")
      expect(texts(found)).to eq("A" => "Tokomaki", "B" => "Sufolaki")
    end
  end

  describe "the option value's own words" do
    {
      "A: Tokomaki" => "Tokomaki", "A. Tokomaki" => "Tokomaki", "A) Tokomaki" => "Tokomaki", "A - Tokomaki" => "Tokomaki", "a: Tokomaki" => "Tokomaki",
      "A: Tokomaki ver." => "Tokomaki", "A: Red apple version" => "Red apple", "A (with LED)" => "with LED", "A(Bikini ver.)" => "Bikini",
      "Black pantyhose" => "Black pantyhose", "Black pantyhose ver." => "Black pantyhose", "Kim Dokja" => "Kim Dokja", "Version: Tokomaki" => "Tokomaki",
      "A: Tokomaki (with LED)" => "Tokomaki (with LED)", "Type 2 armour" => "Type 2 armour", "Tenue d'été" => "Tenue d'été",
      # The label forms a line of the description has, and the letter beside the filler word or in brackets.
      "Version A - Red dress" => "Red dress", "Ver. A: Red dress" => "Red dress", "Edition A Red dress" => "Red dress", "A ver.: Bikini" => "Bikini",
      "A version - Red dress" => "Red dress", "A version with LED" => "with LED", "Tokomaki (A)" => "Tokomaki", "Tokomaki ver. (a)" => "Tokomaki",
      "- A: Tokomaki" => "Tokomaki",
      # Separators the label forms do not know, the letter in brackets first, and a capital letter alone before or behind the words.
      "A：Tokomaki" => "Tokomaki", "A_Tokomaki" => "Tokomaki", "【A】Tokomaki" => "Tokomaki", "(A) Tokomaki" => "Tokomaki", "[A] - Tokomaki" => "Tokomaki",
      "（A）Tokomaki" => "Tokomaki", "A Tokomaki" => "Tokomaki", "a version with LED" => "with LED", "a ver Bikini" => "Bikini", "A with LED" => "with LED", "Tokomaki A" => "Tokomaki", "Tokomaki - A" => "Tokomaki",
      # A word that says nothing alone stands beside one that does.
      "Dr. No" => "Dr. No", "A: With LED" => "With LED", "A: Type 2 armour" => "Type 2 armour", "A: The Only One" => "The Only One", "A: Android 18" => "Android 18",
      "A: Orange dress" => "Orange dress", "a red dress" => "a red dress"
    }.each do |value, text|
      it "takes #{text.inspect} from #{value.inspect}, spelled as the supplier wrote it" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(texts(found)["A"]).to eq(text)
        expect(found.lines.first).to have_attributes(source: "option", origin: "supplier", details: { "option" => "Version", "value" => value })
      end
    end

    # Nothing but a letter, a number or filler words is left: no name to write.
    [ "A", "Version A", "A ver.", "a", "A:", "A.", "1", "A: 2", "A (1)", "Ver. 2", "A: B", "A - X", "Version A:", "A version", "1 (A)", "(A)", "【A】", "A：", "A_", "A 2" ].each do |value|
      it "takes nothing from #{value.inspect}" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(texts(found)).to eq("B" => "Other words")
        expect(found.missing).to eq(%w[A])
      end
    end

    # A word of EMPTY alone, or beside a letter, says nothing of a version.
    %w[Yes No None N/A Type Style Option Model Variant Choice Kind With Without And Or The Only].each do |word|
      it "takes nothing from #{"A: #{word}".inspect}: the word says nothing alone" do
        found = rule([ [ "A", { "Version" => "A: #{word}" } ], [ "B", { "Version" => "Other words" } ] ])

        expect(texts(found)).to eq("B" => "Other words")
        expect(found.passes?(word)).to be(false)
      end
    end

    [ "A: Type A", "Type A", "Style A", "A: yes", "A: No.", "Without", "A: with or without", "Model A" ].each do |value|
      it "takes nothing from #{value.inspect}" do
        expect(rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ]).missing).to eq(%w[A])
      end
    end

    it "gives neither of two letters a line where their words are the same" do
      expect(rule(versions("A: Tokomaki", "B: tokomaki")).lines).to be_empty
      expect(rule(versions("A: Tokomaki", "B: tokomaki")).missing).to eq(%w[A B])
      expect(texts(rule(versions("A: Tokomaki", "B: TOKOMAKI", "C: Mirokami")))).to eq("C" => "Mirokami")
      # Also where one has them from the description.
      expect(rule(versions("A", "B: Girl in red"), [ "A: Girl in red" ]).lines).to be_empty
    end

    # The words belong to the supplier's letter or to ours: nothing says which.
    [
      "B: Tokomaki", "C (with LED)", "X-Tokomaki", "D.Tokomaki", "Version B - Red dress", "B ver.: Bikini", "B version with LED", "Tokomaki (B)", "Version B",
      "Type B", "B with LED", "B Tokomaki", "Tokomaki B", "B：Tokomaki", "B_Tokomaki", "【B】Tokomaki", "(B) Tokomaki", "[B] Tokomaki"
    ].each do |value|
      it "takes nothing from #{value.inspect} for a variant that holds A: the value states another letter" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(found.missing).to eq(%w[A])
      end
    end

    it "takes what follows the letter as it is where brackets are only a part of it" do
      expect(texts(rule(versions("A (with LED) + base", "B: Sufolaki")))).to eq("A" => "(with LED) + base", "B" => "Sufolaki")
    end

    # The cost of reading a capital letter alone as the version's: a name
    # that ends in one states that letter, and is not taken apart for another.
    it "takes nothing from a name that ends in another capital letter alone, and the name without the letter for its own" do
      expect(rule(versions("Mr. X", "Sufolaki")).missing).to eq(%w[A])
      expect(texts(rule(versions("Agent A", "Agent C")))).to eq("A" => "Agent")
      # Two letters whose names differ in the letter alone are not told apart by them.
      expect(rule(versions("Agent A", "Agent B")).lines).to be_empty
    end
  end

  describe "a labelled line of the supplier's description" do
    let(:description) { [ "*Versions", "A: Girl in the red kimono", "Version B - Boy with the wooden sword", "Height: 30cm" ] }

    it "is the line of a bare letter, whole and with the numbers of the lines read" do
      found = rule(versions("A", "Version B"), description)

      expect(texts(found)).to eq("A" => "Girl in the red kimono", "B" => "Boy with the wooden sword")
      expect(found.lines.map(&:source)).to eq(%w[description description])
      expect(found.lines.map(&:origin)).to eq(%w[supplier supplier])
      expect(found.lines.map(&:details)).to eq([
        { "option" => "Version", "value" => "A", "lines" => [ 2 ] }, { "option" => "Version", "value" => "Version B", "lines" => [ 3 ] }
      ])
      expect(found.worded).to eq("A" => [ "Girl in the red kimono" ], "B" => [ "Boy with the wooden sword" ])
    end

    it "comes second: the option value's own words stand where there are any" do
      found = rule(versions("A: Tokomaki", "B"), description)

      expect(found.lines.map { |line| [ line.label, line.text, line.source ] }).to eq([ %w[A Tokomaki option], [ "B", "Boy with the wooden sword", "description" ] ])
    end

    it "is not read for a value that does not state the letter the variant holds" do
      # The value was lettered A in the supplier's order: the description's "A" may be another version.
      found = rule([ [ "A", { "Version" => "12" } ], [ "B", { "Version" => "B" } ] ], description)

      expect(texts(found)).to eq("B" => "Boy with the wooden sword")
      expect(found.missing).to eq(%w[A])
    end

    it "is not read where two texts follow the label, and is where the same text does twice" do
      two = rule(versions("A", "B"), description + [ "A - Another girl" ])
      twice = rule(versions("A", "B"), description + [ "A: Girl in the red kimono" ])

      expect(two.missing).to eq(%w[A])
      expect(texts(twice)["A"]).to eq("Girl in the red kimono")
    end

    it "is never shortened: a text of more than 80 characters is no line" do
      long = "Girl in the red kimono with the paper lantern, the fox mask and the wooden sandals on a bridge"
      found = rule(versions("A", "B"), [ "A: #{long}", "B: #{long[0, 80]}" ])

      expect(long.size).to be > 80
      expect(texts(found)).to eq("B" => long[0, 80])
      expect(found.missing).to eq(%w[A])
    end

    it "does not see a line the cut dropped, and takes no label without a text" do
      found = rule(versions("A", "B"), [ "A: Deposit 50 USD", "B:" ])

      expect(found.lines).to be_empty
      expect(found.missing).to eq(%w[A B])
    end

    it "takes a label without a text for none beside the one that has it" do
      expect(texts(rule(versions("A", "B"), [ "A:", "A: Girl in the red kimono" ]))).to eq("A" => "Girl in the red kimono")
    end

    # "Version A and B share the same head" is labelled A and goes on about B.
    [ "and B share the same head", "or B, as you like", "plus the base of B", "& B share the head", "+ B", ", B and C: the same head", "/ B: same head" ].each do |rest|
      it "takes nothing from a line that goes on from the letter: #{"Version A #{rest}".inspect}" do
        found = rule(versions("A", "B"), [ "Version A #{rest}", "B: Boy with the wooden sword" ])

        expect(found.passes?(rest)).to be(false)
        expect(texts(found)).to eq("B" => "Boy with the wooden sword")
      end
    end

    it "takes nothing from a line that announces something: it ends in a colon" do
      found = rule(versions("A", "B"), [ "Version A: includes:", "- the figure", "B：contains：" ])

      expect(found.lines).to be_empty
      expect([ "includes:", "contains：" ].map { |text| found.passes?(text) }).to eq([ false, false ])
    end

    it "takes nothing where the labelled lines carry a letter the listing does not know: a list of parts, not of versions" do
      parts = [ "A) Figure body", "B) Base", "C) Effect parts" ]

      expect(rule(versions("A", "B"), parts).lines).to be_empty
      expect(rule(versions("A", "B"), parts).missing).to eq(%w[A B])
      # A third version the variants hold, or one the listing offers and the import leaves out, is known.
      expect(texts(rule(versions("A", "B", "C"), parts))).to eq("A" => "Figure body", "B" => "Base", "C" => "Effect parts")
      expect(texts(rule(versions("A", "B"), parts, offered: [ "C" ]))).to eq("A" => "Figure body", "B" => "Base")
      expect(texts(rule(versions("A", "B"), parts, offered: [ "Version C - Deluxe" ]))).to eq("A" => "Figure body", "B" => "Base")
      expect(rule(versions("A", "B"), parts, offered: [ "Deluxe" ]).lines).to be_empty
      expect(rule(versions("A", "B"), parts + [ "D) Stand" ]).lines).to be_empty
    end

    # A stray label is no list that runs on: the letters before it are not all labelled.
    [ "P.S. Prototype shown, the final product may differ", "H: 45cm", "Q: When does it arrive?", "D) Stand" ].each do |stray|
      it "keeps the lines of A and B beside the stray label #{stray.inspect}" do
        found = rule(versions("A", "B"), [ "A: Girl in the red kimono", "B: Boy with the wooden sword", stray ])

        expect(texts(found)).to eq("A" => "Girl in the red kimono", "B" => "Boy with the wooden sword")
      end
    end

    it "stands in for the option's words where those fail a check" do
      found = rule(versions("A: Tokomaki, shipping included", "B: Sufolaki"), [ "A: Girl in the red kimono" ])

      expect(found.lines.map { |line| [ line.label, line.text, line.source ] }).to eq([ [ "A", "Girl in the red kimono", "description" ], %w[B Sufolaki option] ])
    end
  end

  describe "the checks of a line" do
    {
      "a money amount" => "Tokomaki $599", "a currency code beside a number" => "Tokomaki 599 USD", "a currency word beside a number" => "Tokomaki 40 dollars",
      "a price" => "Tokomaki at full price", "payment" => "Tokomaki, deposit only", "shipping" => "Tokomaki with free shipping", "stock" => "Tokomaki, in stock",
      "a table row" => "Tokomaki | Sufolaki", "more than 80 characters" => "Tokomaki #{'and friends ' * 7}",
      "no word" => "12 / 3"
    }.each do |what, value|
      it "drops a text with #{what}: it counts as none" do
        found = rule(versions(value, "Sufolaki"))

        expect(found.passes?(value.squish)).to be(false)
        expect(texts(found)).to eq("B" => "Sufolaki")
        expect(found.missing).to eq(%w[A])
      end
    end

    # What is said about the shop, the sale or the listing: a closed list, each with its example.
    {
      "pre-order" => "Pre-order bonus", "preorder" => "Preorder gift", "pre-orders" => "For pre-orders", "buy now" => "Buy now", "order now" => "Order now, Tokomaki",
      "add to cart" => "Add to cart", "in stock" => "Tokomaki in stock", "out of stock" => "Out of stock", "on sale" => "Tokomaki on sale", "for sale" => "Not for sale",
      "sale" => "Summer sale", "discount" => "With discount", "coupon" => "Coupon inside", "free gift" => "Free gift", "early bird" => "Early bird",
      "limited" => "Limited", "shop exclusive" => "Shop exclusive", "store exclusive" => "Store exclusive figure", "web exclusive" => "Web exclusive",
      "online exclusive" => "Online exclusive", "event exclusive" => "Event exclusive", "convention exclusive" => "Convention exclusive",
      "the supplier's name" => "Fanatic Anime Store special", "the supplier's short name" => "FNC Exclusive",
      "a web address with www" => "Buy at www.example.test", "a web address with a scheme" => "See https://example.test/a", "a domain" => "Tokomaki at example.com",
      "pieces" => "Limit 100pcs", "a piece count" => "Tokomaki 2 pc", "units" => "Tokomaki 300 units", "sets" => "Tokomaki 2 sets", "a run" => "Tokomaki x 300",
      "a number of a run" => "Tokomaki 1 of 500", "a scale" => "Tokomaki 1/6", "a scale with a colon" => "Tokomaki 1:4 size"
    }.each do |what, value|
      it "drops a text with #{what}: #{value.inspect}" do
        found = rule([ [ "A", { "Words" => value } ], [ "B", { "Words" => "Sufolaki" } ] ])

        expect(found.passes?(value)).to be(false)
        expect(texts(found)).to eq("B" => "Sufolaki")
      end
    end

    # A real name is not refused for one word.
    [
      "Bonus head", "Order of the Phoenix", "Exclusive outfit", "Dragon scale armour", "Sailor suit", "Stockings", "Limit Breaker", "Set of 2 swords", "Katana x2",
      "Gift box", "Wholesale Witch", "Dot Com Girl", "Storefront Girl"
    ].each do |value|
      it "passes #{value.inspect}" do
        found = rule([ [ "A", { "Words" => value } ], [ "B", { "Words" => "Sufolaki" } ] ])

        expect(texts(found)).to eq("A" => value, "B" => "Sufolaki")
      end
    end

    it "knows no supplier's name by itself: the names are the listing's supplier's" do
      expect(texts(rule(versions("FNC special", "Sufolaki"), supplier: []))).to eq("A" => "FNC special", "B" => "Sufolaki")
      expect(texts(rule(versions("Fancy special", "Sufolaki")))).to eq("A" => "Fancy special", "B" => "Sufolaki")
    end

    it "takes a supplier's name as a whole word only, whatever its case, and no empty name" do
      named = { supplier: [ "Ace", " ", nil ] }

      expect(texts(rule(versions("Race car driver", "Sufolaki"), **named))).to eq("A" => "Race car driver", "B" => "Sufolaki")
      expect(texts(rule(versions("Spacesuit", "Sufolaki"), **named))).to eq("A" => "Spacesuit", "B" => "Sufolaki")
      expect(texts(rule(versions("ACE special", "Sufolaki"), **named))).to eq("B" => "Sufolaki")
      expect(texts(rule(versions("Special (ace)", "Sufolaki"), **named))).to eq("B" => "Sufolaki")
    end

    it "drops a standing line of the supplier" do
      found = rule(versions("Limited to one per customer", "Sufolaki"), boilerplate: [ /one per customer/i ])

      expect(found.missing).to eq(%w[A])
    end

    it "passes a text of exactly 80 characters, a number beside words and a name with an apostrophe" do
      found = rule(versions("T" * 80, "Tokomaki 2.0", "Lana's mother"))

      expect(texts(found)).to eq("A" => "T" * 80, "B" => "Tokomaki 2.0", "C" => "Lana's mother")
    end
  end

  describe "the line of a set" do
    it "names both letters where the option has exactly two lettered values" do
      found = rule([ [ "A", { "Version" => "A" } ], [ "B", { "Version" => "B" } ], [ "Combo", { "Version" => "Both" } ] ])

      expect(found.lines.sole).to have_attributes(
        label: "Combo", text: "A and B", source: "letters", origin: "derived", details: { "option" => "Version", "value" => "Both", "members" => %w[A B] }
      )
      expect(found.missing).to eq(%w[A B])
    end

    { "A+B" => %w[A B], "A + C set" => %w[A C], "Combo (B+C)" => %w[B C], "B & C" => %w[B C], "a and c" => %w[A C], "A, B and C" => %w[A B C], "C+A" => %w[C A], "Version A + Version B" => %w[A B] }.each do |value, members|
      it "names #{members.inspect} for the set #{value.inspect} beside three letters" do
        found = rule([ [ "A", { "Version" => "A" } ], [ "B", { "Version" => "B" } ], [ "C", { "Version" => "C" } ], [ "Combo", { "Version" => value } ] ])

        expect(found.lines.detect { |line| line.label == "Combo" }&.details&.fetch("members")).to eq(members)
      end
    end

    [ "Both", "Set", "A+D", "A+A", "A", "Combo A", "A+Tokomaki", "A+B+Bonus" ].each do |value|
      it "has none for #{value.inspect} beside three letters: code does not know its members" do
        found = rule([ [ "A", { "Version" => "A" } ], [ "B", { "Version" => "B" } ], [ "C", { "Version" => "C" } ], [ "Combo", { "Version" => value } ] ])

        expect(found.lines.map(&:label)).not_to include("Combo")
      end
    end

    # The owner's review of 2026-12-24: a wrong line is worse than none.
    describe "beside two letters" do
      let(:ab) { [ [ "A", { "Version" => "A: Tokomaki" } ], [ "B", { "Version" => "B: Sufolaki" } ] ] }

      def combo(value, variants = ab, offered: [])
        rule(variants + [ [ "Combo", { "Version" => value } ] ], offered: offered).lines.detect { |line| line.label == "Combo" }&.text
      end

      # Nothing but a set word, each with its example.
      [ "Combo", "combo set", "Set", "Full Set", "Both", "Bundle", "Combo ver.", "Combo  version" ].each do |value|
        it "names both for the bare set word #{value.inspect} where the option offers nothing else" do
          expect(combo(value)).to eq("A and B")
        end

        it "has none for #{value.inspect} where the listing offers another version: the set may hold it" do
          expect(combo(value, offered: [ "C: Mirokami" ])).to be_nil
          expect(combo(value, ab + [ [ "Deluxe", { "Version" => "Deluxe" } ] ])).to be_nil
        end
      end

      # C is a version of the listing the import leaves out (its price): it is not on offer.
      [ "A+B+C", "A+C", "Combo (A+C)", "A+Bonus", "B+Deluxe", "Set of 3", "Combo + bust", "All three", "A", "Combo A", "Double set", "Complete collection" ].each do |value|
        it "has none for #{value.inspect}: it names something code does not know, or a letter that is not on offer" do
          expect(combo(value)).to be_nil
          expect(combo(value, offered: [ "C: Mirokami" ])).to be_nil
        end
      end

      [ "A+B", "A + B set", "Combo (A+B)", "Combo A & B", "Bundle: A and B", "B+A" ].each do |value|
        it "names the letters #{value.inspect} names, also where the listing offers another version" do
          expect(combo(value, offered: [ "C: Mirokami" ])).to eq(value == "B+A" ? "B and A" : "A and B")
        end
      end
    end

    it "has none where the set has the value of a letter, also where that value is a set word" do
      found = rule([ [ "A", { "Version" => "Both" } ], [ "B", { "Version" => "Sufolaki" } ], [ "Combo", { "Version" => "Both" } ] ])

      expect(found.values).to eq("A" => "Both", "B" => "Sufolaki")
      expect(found.lines.map(&:label)).not_to include("Combo")
    end

    it "has none where the sets have two values, a letter's value, no value, or no option tells the letters apart" do
      ab = [ [ "A", { "Version" => "Tokomaki" } ], [ "B", { "Version" => "Sufolaki" } ] ]
      two = rule(ab + [ [ "Combo", { "Version" => "Both" } ], [ "Combo (Exclusive)", { "Version" => "Set" } ] ])
      shared = rule(ab + [ [ "Combo", { "Version" => "Tokomaki" } ] ])
      none = rule(ab + [ [ "Combo", {} ] ])
      untold = rule([ [ "A", { "Version" => "Same" } ], [ "B", { "Version" => "Same" } ], [ "Combo", { "Version" => "Both" } ] ])

      expect([ two, shared, none, untold ].flat_map { |found| found.lines.map(&:label) }).not_to include("Combo")
    end

    it "joins the members with each language's own word" do
      expect(described_class.sentence(%w[A B])).to eq("A and B")
      expect(described_class.sentence(%w[A B], "de")).to eq("A und B")
      expect(described_class.sentence(%w[A B C], "fr")).to eq("A, B et C")
      expect(described_class.sentence(%w[A B C], "it")).to eq("A, B and C")
    end
  end

  describe ".shown" do
    def row(label, text, source: "option", locked: false, details: {})
      PreparedVersionLine.new(label: label, text: text, source: source, details: details, locked_fields: locked ? %w[text] : [])
    end

    # The variants by their editions, with the keys v0, v1, … in that order.
    def held(*editions) = editions.each_with_index.map { |edition, index| described_class::Variant.new(variant_key: "v#{index}", edition: edition, options: {}) }

    let(:rows) do
      [
        row("Combo", "A and B", source: "letters", details: { "members" => %w[A B] }), row("B", "Sufolaki"), row("A", "Tokomaki"), row("C", "Gone"),
        row("Exclusive", "Extra bust")
      ]
    end

    it "gives the lines of the labels the editions hold, letters first, then the set" do
      expect(described_class.shown(rows, held("Regular A", "B", "Combo"))).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A and B" ] ])
    end

    it "keeps a row whose label no variant holds out, and shows nothing without a letter" do
      expect(described_class.shown(rows, held("A"))).to eq([ %w[A Tokomaki] ])
      expect(described_class.shown(rows, held("Regular", "Combo"))).to be_empty
    end

    it "leaves a row without a text out" do
      expect(described_class.shown([ row("A", nil), row("B", "Sufolaki") ], held("A", "B"))).to eq([ %w[B Sufolaki] ])
    end

    it "is the same in every language, but for the word that joins a set's members" do
      expect(described_class.shown(rows, held("A", "B", "Combo"), language: "de")).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A und B" ] ])
      expect(described_class.shown(rows, held("A", "B", "Combo"), language: "fr").last).to eq([ "Combo", "A et B" ])
    end

    it "shows a set's line a person wrote as they wrote it, in every language" do
      written = [ row("A", "Tokomaki"), row("Combo", "Both figures", source: "letters", locked: true, details: { "members" => %w[A B] }) ]

      expect(described_class.shown(written, held("A", "Combo"), language: "de").last).to eq([ "Combo", "Both figures" ])
    end

    # Review of 2026-12-24: a person's line stays on its letter when the editions are swapped.
    describe "a person's line and the variants its label was on" do
      let(:mine) { row("A", "The elder sister", locked: true, details: { "held_by" => %w[v0] }) }

      it "names the variants a label is on by their keys, a set's too" do
        variants = held("Regular A", "B", "Exclusive A", "Combo", "Combo (Exclusive)", "Deluxe")

        expect(%w[A B Combo C].map { |label| described_class.holders(variants, label) }).to eq([ %w[v0 v2], %w[v1], %w[v3 v4], [] ])
      end

      it "is shown while its label is on the variants it was written for, and not once it is on others" do
        expect(described_class.shown([ mine, row("B", "Sufolaki") ], held("A", "B"))).to eq([ [ "A", "The elder sister" ], %w[B Sufolaki] ])
        expect(described_class.outdated?(mine, held("A", "B"))).to be(false)

        swapped = held("B", "A")
        expect(described_class.outdated?(mine, swapped)).to be(true)
        expect(described_class.shown([ mine, row("B", "Sufolaki") ], swapped)).to eq([ %w[B Sufolaki] ])
        # Another variant with the letter: the line was written for one.
        expect(described_class.outdated?(mine, held("Regular A", "B", "Exclusive A"))).to be(true)
      end

      it "is never outdated where it is not a person's, or was written before the variants were kept" do
        expect(described_class.outdated?(row("A", "Tokomaki", details: { "held_by" => %w[v9] }), held("A", "B"))).to be(false)
        expect(described_class.outdated?(row("A", "Mine", locked: true), held("B", "A"))).to be(false)
        expect(described_class.outdated?(row("A", "Mine", locked: true, details: { "held_by" => [] }), held("B", "A"))).to be(false)
      end
    end
  end

  # From the rows: what .for reads of a prepared product and its listing.
  describe ".for" do
    let(:supplier) { create(:fnc_supplier) }
    let(:product) do
      supplier_listing(supplier: supplier, variants: [
        { variant_key: "a", name: "A", options: { "Version" => "A:  Tokomaki 1/6", "Scale" => "1/6 Scale" } },
        { variant_key: "b", name: "B", options: { "Version" => "B: Sufolaki 1/6", "Scale" => "1/6 Scale" } },
        { variant_key: "c", name: "C", options: { "Version" => "C: Mirokami 1/6", "Scale" => "1/6 Scale" } },
        { variant_key: "d", name: "D", options: { "Version" => "D: Fanatic Anime Store special", "Scale" => "1/6 Scale" } },
        { variant_key: "set", name: "Set", options: { "Version" => "Combo", "Scale" => "1/6 Scale" } }
      ])
    end
    let(:prepared) { create(:prepared_product, supplier_product: product) }

    before do
      { "a" => "A", "b" => "B", "c" => "C", "d" => "D", "set" => "Combo" }.each { |key, edition| create(:prepared_variant, prepared_product: prepared, variant_key: key, edition: edition) }
      prepared.variants.find_by!(variant_key: "c").update!(status: "withdrawn")
    end

    it "reads the active variants with the listing's values, each without its scale, and every value the listing offers" do
      found = described_class.for(prepared.reload)

      expect(found.letters).to eq(%w[A B D])
      expect(found.option).to eq("Version")
      expect(found.values).to eq("A" => "A: Tokomaki", "B" => "B: Sufolaki", "D" => "D: Fanatic Anime Store special")
      expect(found.labelled.map { |variant| [ variant.variant_key, variant.edition, variant.options ] }).to include([ "a", "A", { "Version" => "A: Tokomaki" } ])
      expect(found.offered).to eq([ "A: Tokomaki", "B: Sufolaki", "C: Mirokami", "Combo", "D: Fanatic Anime Store special" ])
    end

    it "gives no line with the supplier's name, and none to a bare set beside a version that is left out" do
      found = described_class.for(prepared.reload)

      expect(texts(found)).to eq("A" => "Tokomaki", "B" => "Sufolaki")
      expect(found.missing).to eq(%w[D])
    end
  end
end
