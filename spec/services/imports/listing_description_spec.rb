require "rails_helper"

# The lines of a listing's description the variant question carries
# (owner, 2026-12-21, #96): the stored text, cut by code, line by line.
# The four recorded FNC pages are the evidence of what the boilerplate is.
RSpec.describe Imports::ListingDescription do
  let(:boilerplate) { Suppliers::Fnc::Adapter.description_boilerplate }

  def cut(text) = described_class.new(text, boilerplate: boilerplate)
  def stored(name) = parse_fnc_product(name).description

  describe "the cut, on the recorded pages" do
    it "leaves nothing of Messmer's, Ruri's and Yagami's descriptions: they say nothing about the product" do
      %w[messmer ruri yagami].each do |name|
        description = cut(stored(name))

        expect(description.stored.size).to eq(18), name
        expect(description.lines).to eq([]), name
        expect(description).not_to be_any
      end
    end

    it "keeps Naruto's 23 lines about the product, word for word and in their order, and none of the shipping table" do
      description = cut(stored("naruto_in_stock"))

      expect(description.lines.size).to eq(23)
      expect(description.lines.first).to eq("*Configuration")
      expect(description.lines).to include("Weapon accessories", "- Rasengan x2 (LED illuminated)", "Bonus", "EX: extra DLC", "- Cloth scroll *1")
      expect(description.lines.last).to eq("- Cloth scroll *1")
      expect(description.lines).to eq(stored("naruto_in_stock").split("\n")[1, 23])
      expect(description.lines.join("\n")).not_to include("USD", "Shipping", " | ", "FNC Select", "$")
    end

    it "never changes what the parser stores: the cut is the import layer's" do
      text = stored("yagami")
      cut(text)

      expect(text).to include("Deposit:79USD/129USD(paid now)", "FNC Select – Artistry in every detail.")
    end
  end

  describe "each rule alone" do
    it "cuts a table row" do
      expect(cut("United States | / | $40/40-65USD").lines).to eq([])
      expect(cut("Region | Scale/Version | Shipping cost range").cut_reason("Region | Scale/Version | Shipping cost range")).to eq(:table_row)
      expect(cut("A | B").lines).to eq([])
    end

    it "cuts a line with a money amount, whatever else it says" do
      expect(cut("B: with LED and backdrop, 349USD").lines).to eq([])
      expect(cut("Deluxe adds $40").lines).to eq([])
      expect(cut("x").cut_reason("Second month:80USD/110USD")).to eq(:money_amount)
      expect(cut("A 1/4 scale statue, 2.0 version").lines).to eq([ "A 1/4 scale statue, 2.0 version" ])
    end

    it "cuts a line that names payment, shipping or stock" do
      [
        "Payment Plan", "we will send invoice to your Paypal every 15th month", "Estimated Shipping cost",
        "*All above delivery method we used STANDARD delivery method", "No refunds after the deposit", "Instalments are possible", "Only 3 in stock"
      ].each do |line|
        expect(cut(line).lines).to eq([]), line
        expect(cut("x").cut_reason(line)).to eq(:payment_or_shipping), line
      end
    end

    # The words the review of #96 asked for, each on a line of its own: a
    # word is matched whole, case ignored.
    {
      "price" => "Price on request", "prices" => "Prices go up after the pre-order", "cost" => "Cost covers the statue", "total" => "Total of two parts",
      "balance" => "The balance is due on arrival of the goods", "monthly" => "Monthly plan available", "per month" => "Pay per month",
      "installment" => "One installment", "installments" => "Three installments", "instalment" => "One instalment", "instalments" => "Three instalments",
      "layaway" => "Layaway possible", "arrival" => "Expected arrival soon", "eta" => "ETA late in the year", "ships" => "Ships after the factory finishes",
      "sold out" => "Version A is sold out", "units left" => "Only two units left", "quantity" => "Quantity is limited", "pieces" => "Limited to 299 pieces",
      "refundable" => "Not refundable", "klarna" => "Klarna accepted", "bank transfer" => "Bank transfer accepted", "deadline" => "The deadline is near",
      "deposit" => "Deposit", "paypal" => "PayPal accepted"
    }.each do |word, line|
      it "cuts a line that names \"#{word}\": #{line.inspect}" do
        expect(cut(line).lines).to eq([])
        expect(cut(line).cut_reason(line)).to eq(:payment_or_shipping)
      end
    end

    it "matches those words whole: \"Pricey\", \"Totally\", \"Etape\" and \"spaceships\" are kept" do
      lines = [ "Pricey details on the cape", "Totally hand painted", "Etape one of the sculpt", "Two spaceships on the base", "A piece of armour" ]

      expect(cut(lines.join("\n")).lines).to eq(lines)
    end

    it "cuts \"release\" only beside a time: \"Wind Release: Rasenshuriken\" is an attack" do
      expect(cut("Releases in Q3 2027\nRelease soon\nRelease TBA").lines).to eq([])
      expect(cut("- Wind Release: Rasenshuriken (LED illuminated)").lines).to eq([ "- Wind Release: Rasenshuriken (LED illuminated)" ])
    end

    # A currency word beside a number, glued or not; each its own example.
    [
      "79 USD", "79usd", "USD40", "usd 40", "79 dollars", "40 US dollars", "79 euros", "79 euro", "79 EUR", "EUR79", "800 CNY", "RMB 500", "500 yuan",
      "50 GBP", "12000 JPY", "12000yen", "Yen 12000"
    ].each do |amount|
      it "cuts a line with the amount #{amount.inspect}" do
        line = "Version B: #{amount}"
        expect(cut(line).lines).to eq([])
        expect(cut(line).cut_reason(line)).to eq(:money_amount)
      end
    end

    it "keeps a currency word without a number, and a number without a currency word" do
      lines = [ "Dollar sign on the base", "Head sculpt *2", "The yen symbol is printed on the coin" ]

      expect(cut(lines.join("\n")).lines).to eq(lines)
    end

    it "cuts a label line of a price, a deposit, a month of the plan, an edition size, a scale or a release time" do
      [
        "Price: on request", "Full price: see above", "Balance: later", "First month: half", "3rd month: the rest", "Edition size: 299",
        "ES: 500 pcs", "Limited quantity: 300", "Scale: 1/4", "- Scale：1/6", "Release time: Q3 2027", "Estimated release time: 2027",
        "Release date: soon", "ETA: Q2"
      ].each do |line|
        expect(cut("x").cut_reason(line)).to eq(:label), line
      end
      expect(cut("Limited: with an extra head").lines).to eq([ "Limited: with an extra head" ])
      expect(cut("Scaled down from the 1/4 version").lines).to eq([ "Scaled down from the 1/4 version" ])
    end

    it "cuts the supplier's standing line, and only where the adapter names one" do
      line = "FNC Select – Artistry in every detail. Redefine collection with excellence."

      expect(cut(line).lines).to eq([])
      expect(cut("x").cut_reason(line)).to eq(:boilerplate)
      expect(described_class.new(line).lines).to eq([ line ])
      expect(Suppliers::BaseAdapter.description_boilerplate).to eq([])
    end

    it "keeps a line about the product as it is: nothing is rewritten or joined" do
      text = "A: Statue only\n\n  B:   with   LED  base\r\nC) with backdrop"

      expect(cut(text).lines).to eq([ "A: Statue only", "B: with LED base", "C) with backdrop" ])
    end
  end

  describe ".for a supplier's listing" do
    it "takes the standing lines from the listing's adapter, so that the import layer has no branch per supplier" do
      product = create(:product, supplier: create(:fnc_supplier), description: "FNC Select – Artistry in every detail. Redefine collection with excellence.\nA: statue only")

      expect(described_class.for(product).lines).to eq([ "A: statue only" ])
      expect(described_class.for(build(:product, description: nil)).lines).to eq([])
    end
  end

  describe "the bounds" do
    it "takes at most 60 lines" do
      expect(cut((1..80).map { |number| "Part #{number}" }.join("\n")).lines.size).to eq(60)
    end

    it "takes whole lines up to 2,500 characters and leaves the rest out" do
      lines = Array.new(30) { |index| "#{index} #{'x' * 97}" }
      description = cut(lines.join("\n"))

      expect(description.lines.sum(&:size)).to be <= 2_500
      expect(description.lines).to eq(lines.first(description.lines.size))
      expect(description.lines.size).to eq(2_500 / 100)
    end

    it "takes exactly 2,500 characters, and not one more" do
      lines = Array.new(10) { |index| "#{index}#{'x' * 249}" }

      expect(cut(lines.join("\n")).lines).to eq(lines)
      expect(cut([ *lines, "y" ].join("\n")).lines).to eq(lines)
    end

    it "shortens a line longer than 300 characters to 300" do
      expect(cut("x" * 400).lines).to eq([ "x" * 300 ])
    end

    it "has its bounds as constants" do
      expect([ described_class::MAX_LINES, described_class::LIMIT, described_class::LINE_LIMIT ]).to eq([ 60, 2_500, 300 ])
    end
  end

  # docs/AI.md, "The description prompt", names these as what the closed lists do not reach.
  it "keeps a date, a scale or an edition size said in other words than the lists have" do
    kept = [ "Pre-order closes on June 30", "Expected Q3 2027", "Scale 1/4 and 1/6 available", "Edition size is 299" ]

    expect(cut([ *kept, "Scale: 1/4", "Edition size: 299", "Order deadline June 30" ].join("\n")).lines).to eq(kept)
  end

  # #100: the description prompt writes from the supplier's prose.
  describe "the lines with a long one whole" do
    let(:prose) { "She stands on a cliff above the sea. " * 20 }

    it "are the same lines where none is long, and leave the bounded ones as they are" do
      short = cut("EX: extra ship parts\nDeposit:79USD\n- Kunai *2")
      expect(short.long_lines).to eq(short.lines).and eq([ "EX: extra ship parts", "- Kunai *2" ])

      long = cut("Intro\n#{prose}\nPrice:609USD\nLast")
      expect(long.long_lines).to eq([ "Intro", prose.squish, "Last" ])
      expect(long.lines).to eq([ "Intro", prose.squish[0, 300], "Last" ])
    end

    it "hold at most 2,500 characters in all: the line that passes them is cut at a word, and nothing follows" do
      lines = cut([ *Array.new(3) { |index| "#{index} #{prose}" }, "4 #{prose}", "Last" ].join("\n")).long_lines

      expect(lines.size).to eq(4)
      expect(lines.sum(&:size)).to be_between(2_480, 2_500)
      expect(lines.last).to end_with("…")
      expect("4 #{prose}").to start_with("#{lines.last.delete_suffix('…')} ")
      # Wherever the bound falls in a word.
      ends = (0..6).map { |offset| cut("#{'x' * (2_470 + offset)}\nbackdrop backdrop backdrop backdrop").long_lines.last }
      expect(ends).to all(match(/\A(backdrop ?)+…\z/))
      expect(cut("x" * 2_500).long_lines).to eq([ "x" * 2_500 ])
      expect(cut("x" * 2_501).long_lines).to eq([ "#{'x' * 2_499}…" ])
    end

    it "leave a line out of which no whole word fits, and stop at 60 lines" do
      expect(cut("#{'x' * 2_495}\nCliffside base").long_lines).to eq([ "x" * 2_495 ])
      expect(cut("#{'x' * 2_500}\nCliffside base").long_lines).to eq([ "x" * 2_500 ])
      expect(cut(Array.new(61) { |index| "Part #{index}" }.join("\n")).long_lines.size).to eq(60)
    end
  end

  describe "the lines that name a value" do
    # Each label form with its example; a form is added only with one.
    it "reads a letter with a separator: \"A: …\", \"B. …\", \"C) …\", \"D - …\", also after a bullet" do
      description = cut("A: statue only\nB. with a scenic base\nC) with a backdrop\nD - with LED\n- E: with a second figure\n• F) bust")

      expect(%w[A B C D E F].map { |letter| description.naming(letter) }).to eq([ [ 1 ], [ 2 ], [ 3 ], [ 4 ], [ 5 ], [ 6 ] ])
      expect(description.worded("B")).to eq([ "with a scenic base" ])
    end

    it "reads a filler word before the letter: \"Version A\", \"Ver. B: …\", \"Edition C\"" do
      description = cut("Version A\nVer. B: with LED\nEdition C - the bust\nColour D: red")

      expect(%w[A B C D].map { |letter| description.naming(letter) }).to eq([ [ 1 ], [ 2 ], [ 3 ], [ 4 ] ])
      expect(description.worded("A")).to eq([ "" ])
      expect(description.worded("B")).to eq([ "with LED" ])
      expect(description.worded("C")).to eq([ "the bust" ])
    end

    it "reads the letter before \"ver.\", \"version\" or \"edition\" and a separator or the end: \"A ver.: …\", \"B version\", \"C edition - …\"" do
      description = cut("A ver.: statue only\nB version\nC edition - with backdrop")

      expect(%w[A B C].map { |letter| description.naming(letter) }).to eq([ [ 1 ], [ 2 ], [ 3 ] ])
      expect(description.worded("A")).to eq([ "statue only" ])
      expect(description.worded("C")).to eq([ "with backdrop" ])
    end

    it "takes no letter followed by a word, and no \"e.g.\" or \"i.e.\", for a label" do
      [
        "A stunning statue", "A version with LED is also available", "Version Alpha", "Edition size kept small", "A ver. statue only", "Bonus", "- A statue",
        "e.g. a red base", "E.g. a red base", "i.e. the larger base", "- i.e. the larger base"
      ].each do |line|
        description = cut(line)
        expect(description.label(line)).to be_nil, line
        expect(description.naming("A")).to eq([]), line
        expect(description.naming("B")).to eq([]), line
        expect(description.naming("E")).to eq([]), line
        expect(description.naming("I")).to eq([]), line
      end
    end

    it "names a worded value where its own words stand in the line, in their order" do
      description = cut("*Configuration\nEX: extra DLC\nThe bareleg version comes with shoes\nLeg bare, no shoes\nRegular version: statue only")

      expect(description.naming("EX ver.")).to eq([ 2 ])
      expect(description.naming("Bareleg")).to eq([ 3 ])
      expect(description.naming("Regular")).to eq([ 5 ])
      expect(description.naming("Black pantyhose")).to eq([])
    end

    it "names a value by its whole words only, never inside another word" do
      description = cut("A pinkish dress\nRedline armour\nPink: the dress\nThe red-haired figure")

      expect(description.naming("Pink")).to eq([ 3 ])
      expect(description.naming("Red")).to eq([ 4 ])
      expect(description.naming("Dark red")).to eq([])
    end

    it "names a value with a letter by its label and by its words, never by a bare letter in running text" do
      description = cut("A: Red dress\nB (with LED): the base lights up\nA lit base\nThe second version comes with LED")

      expect(description.naming("A")).to eq([ 1 ])
      expect(description.naming("Version A")).to eq([ 1 ])
      expect(description.naming("A: Red apple")).to eq([ 1 ])
      expect(description.naming("B (with LED)")).to eq([ 2 ])
    end

    it "reads the letter of an option value: bare, the supplier's, or before a parenthesis" do
      expect(%w[A Version\ B b].map { |text| described_class.letter_of(text) }).to eq(%w[A B B])
      expect(described_class.letter_of("A: Red apple")).to eq("A")
      expect(described_class.letter_of("B (with LED)")).to eq("B")
      expect([ "Bareleg", "EX ver", "Regular", "A stunning", "" ].map { |text| described_class.letter_of(text) }).to all(be_nil)
    end

    it "gives every line labelled with a letter, so that two lines with different words can be told" do
      description = cut("A: Regular version\nA: Deluxe version\nA: Deluxe base not included")

      expect(description.worded("A")).to eq([ "Regular version", "Deluxe version", "Deluxe base not included" ])
      expect(description.labelled_lines("A")).to eq([ 1, 2, 3 ])
      expect(description.worded("B")).to eq([])
    end
  end

  # A colour written in the description (#96, BD): right after the
  # value's label, filler words aside, and no other of the shop's colours.
  describe "#states_colour?" do
    let(:colours) { [ "Red", "Dark red", "Blue", "Gray", "Black" ] }

    it "reads the colour right after the label: \"A: Red\", \"A: Red dress\", \"B - Blue version\", \"Version C: Colour grey\"" do
      description = cut("A: Red dress\nB - Blue version\nVersion C: Colour grey\nD: dark red cape")

      expect(description.states_colour?("A", "Red", colours)).to be(true)
      expect(description.states_colour?("B", "Blue", colours)).to be(true)
      expect(description.states_colour?("Version C", "Gray", colours)).to be(true)
      expect(description.states_colour?("D", "Dark red", colours)).to be(true)
      expect(description.states_colour?("Collector", "Red", colours)).to be(false), "a value without a letter reads no labelled line, not even A's"
    end

    it "refuses a colour later in the line, a second colour, another letter's line, a part of a colour, and a value without a letter" do
      description = cut("A: Regular statue on a red base\nB: Red or blue dress\nC: Red\nD: dark red cape")

      expect(description.states_colour?("A", "Red", colours)).to be(false)
      expect(description.states_colour?("B", "Red", colours)).to be(false)
      expect(description.states_colour?("E", "Red", colours)).to be(false)
      expect(description.states_colour?("D", "Red", colours)).to be(false)
      expect(description.states_colour?("Collector", "Red", colours)).to be(false)
    end
  end
end
