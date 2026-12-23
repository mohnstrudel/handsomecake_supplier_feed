require "rails_helper"

# What the letters of a product's variants stand for, as the description
# says it (owner, 2026-12-23, #117): lines by code from the supplier's
# words, never a name that is invented. The rule is pure: variants in,
# lines out.
RSpec.describe Imports::VersionLines do
  # variants: [ [ edition, { option => value } ] ]; lines: the supplier's description.
  def rule(variants, lines = [], boilerplate: [])
    described_class.new(
      variants: variants.map { |edition, options| described_class::Variant.new(edition: edition, options: options) },
      description: Imports::ListingDescription.new(lines.join("\n"), boilerplate: boilerplate)
    )
  end

  def texts(rule) = rule.lines.to_h { |line| [ line.label, line.text ] }
  def versions(*values, option: "Version") = values.each_with_index.map { |value, index| [ ("A".ord + index).chr, { option => value } ] }

  describe "the letters" do
    it "are the letters the editions are or carry, each once and sorted" do
      found = rule([ [ "Regular B", {} ], [ "Exclusive A", {} ], [ "Regular A", {} ], [ "Exclusive B", {} ], [ "Combo", {} ], [ "Combo (Exclusive)", {} ] ])

      expect(found.letters).to eq(%w[A B])
      expect(found.labels).to eq(%w[A B Combo])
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
      "- A: Tokomaki" => "Tokomaki"
    }.each do |value, text|
      it "takes #{text.inspect} from #{value.inspect}, spelled as the supplier wrote it" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(texts(found)["A"]).to eq(text)
        expect(found.lines.first).to have_attributes(source: "option", origin: "supplier", details: { "option" => "Version", "value" => value })
      end
    end

    # Nothing but a letter, a number or filler words is left: no name to write.
    [ "A", "Version A", "A ver.", "a", "A:", "A.", "1", "A: 2", "A (1)", "Ver. 2", "A: B", "A - X", "Version A:", "A version", "1 (A)", "(A)" ].each do |value|
      it "takes nothing from #{value.inspect}" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(texts(found)).to eq("B" => "Other words")
        expect(found.missing).to eq(%w[A])
      end
    end

    # The words belong to the supplier's letter or to ours: nothing says which.
    [ "B: Tokomaki", "C (with LED)", "X-Tokomaki", "D.Tokomaki", "Version B - Red dress", "B ver.: Bikini", "B version with LED", "Tokomaki (B)", "Version B" ].each do |value|
      it "takes nothing from #{value.inspect} for a variant that holds A: the value states another letter" do
        found = rule([ [ "A", { "Version" => value } ], [ "B", { "Version" => "Other words" } ] ])

        expect(found.missing).to eq(%w[A])
      end
    end

    it "takes nothing from a letter with brackets and more: code does not take it apart" do
      expect(rule(versions("A (with LED) + base", "B: Sufolaki")).missing).to eq(%w[A])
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

    { "A+B" => %w[A B], "A + C set" => nil, "B & C" => %w[B C], "a and c" => %w[A C], "A, B and C" => %w[A B C], "C+A" => %w[C A], "Version A + Version B" => %w[A B] }.each do |value, members|
      it "names #{members.inspect} for the set #{value.inspect} beside three letters" do
        found = rule([ [ "A", { "Version" => "A" } ], [ "B", { "Version" => "B" } ], [ "C", { "Version" => "C" } ], [ "Combo", { "Version" => value } ] ])

        expect(found.lines.detect { |line| line.label == "Combo" }&.details&.fetch("members")).to eq(members)
      end
    end

    [ "Both", "Set", "A+D", "A+A", "A", "A+Tokomaki" ].each do |value|
      it "has none for #{value.inspect} beside three letters: code does not know its members" do
        found = rule([ [ "A", { "Version" => "A" } ], [ "B", { "Version" => "B" } ], [ "C", { "Version" => "C" } ], [ "Combo", { "Version" => value } ] ])

        expect(found.lines.map(&:label)).not_to include("Combo")
      end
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

    let(:rows) do
      [
        row("Combo", "A and B", source: "letters", details: { "members" => %w[A B] }), row("B", "Sufolaki"), row("A", "Tokomaki"), row("C", "Gone"),
        row("Exclusive", "Extra bust")
      ]
    end

    it "gives the lines of the labels the editions hold, letters first, then the set" do
      expect(described_class.shown(rows, [ "Regular A", "B", "Combo" ])).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A and B" ] ])
    end

    it "keeps a row whose label no variant holds out, and shows nothing without a letter" do
      expect(described_class.shown(rows, %w[A])).to eq([ %w[A Tokomaki] ])
      expect(described_class.shown(rows, %w[Regular Combo])).to be_empty
    end

    it "leaves a row without a text out" do
      expect(described_class.shown([ row("A", nil), row("B", "Sufolaki") ], %w[A B])).to eq([ %w[B Sufolaki] ])
    end

    it "is the same in every language, but for the word that joins a set's members" do
      expect(described_class.shown(rows, %w[A B Combo], language: "de")).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A und B" ] ])
      expect(described_class.shown(rows, %w[A B Combo], language: "fr").last).to eq([ "Combo", "A et B" ])
    end

    it "shows a set's line a person wrote as they wrote it, in every language" do
      written = [ row("A", "Tokomaki"), row("Combo", "Both figures", source: "letters", locked: true, details: { "members" => %w[A B] }) ]

      expect(described_class.shown(written, %w[A Combo], language: "de").last).to eq([ "Combo", "Both figures" ])
    end
  end
end
