require "rails_helper"

# Two options that both give an edition (#116), from the supplier's options
# to the description the shop gets (#117): the letters of "Regular A" and
# "Exclusive A" are explained by one line, "A: Kim Dokja", and the set of
# either tier by the line of "Combo".
RSpec.describe "The lines of the letters two options give" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:names) { [ "Regular A", "Regular B", "Combo", "Exclusive A", "Exclusive B", "Exclusive Combo" ] }
  let(:extra) { [ "No", "Extra Kim Dokja Bust" ] }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(
      editions: [ "A", "B", "C", "Combo", "Combo (both)", "Exclusive Combo", "Deluxe Combo", "Regular", "Deluxe", "Exclusive" ] + %w[Regular Deluxe Exclusive].product(%w[A B C]).map { |name| name.join(" ") },
      colours: %w[Red Blue]
    )
    stub_openai_pipeline
  end

  def listing(tier, which, title: "【PRE-ORDER】Utopia Studio 1:6 Kim Dokja & Yoo Joonghyuk", character: "Kim Dokja & Yoo Joonghyuk", external_id: "pair")
    (tier_name, tiers), (which_name, ones) = tier.first, which.first
    supplier_listing(
      supplier: supplier, original_title: title, franchise: "Elden Ring", character: character, studio: "Utopia Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2, external_id: external_id,
      variants: tiers.product(ones).each_with_index.map do |(one_tier, one), index|
        { variant_key: "v#{index}", name: "#{one_tier} | #{one}", options: { tier_name => one_tier, which_name => one }, full_price: BigDecimal(300 + (10 * index)) }
      end
    )
  end

  def run(product) = prepare(product).prepared.reload
  def editions(prepared) = prepared.variants.reload.order(:id).map(&:edition)
  def rows(prepared) = prepared.version_lines.reload.to_h { |row| [ row.label, [ row.text, row.source, row.origin_of("text") ] ] }
  def record(prepared) = prepared.steps.reload.find_by(name: "version_lines")
  def note(prepared) = prepared.reload.notes.detect { |entry| entry["code"] == "version_lines_missing" }
  def versions(html) = html[%r{<h4>[^<]*</h4>\n<ul>\n(?:  <li>[^<]*</li>\n)+</ul>\z}]

  it "explains the issue's own listing: a line per figure and one for the set, in the description the shop gets and in its translations" do
    prepared = run(listing({ "DLC" => extra }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk", "Both" ] }))

    expect(editions(prepared)).to eq(names)
    expect(rows(prepared)).to eq("A" => [ "Kim Dokja", "option", "supplier" ], "B" => [ "Yoo Joonghyuk", "option", "supplier" ], "Combo" => [ "A and B", "letters", "derived" ],
                                  "Exclusive" => [ "Extra Kim Dokja Bust", "option", "supplier" ])
    expect(prepared.version_lines_for).to eq([ [ "A", "Kim Dokja" ], [ "B", "Yoo Joonghyuk" ], [ "Combo", "A and B" ], [ "Exclusive", "Extra Kim Dokja Bust" ] ])
    expect(record(prepared).details).to include("letters" => %w[A B], "option" => "Version", "lines" => { "A" => "option", "B" => "option", "Combo" => "letters", "Exclusive" => "option" }, "missing" => [])
    expect(note(prepared)).to be_nil
    expect(prepared).to have_attributes(state: "ready", eligibility: "eligible")

    read_shop_references
    plan = Shopify::ProductPlan.call(prepared)
    expect(versions(plan.product["descriptionHtml"])).to eq("<h4>Versions</h4>\n<ul>\n  <li>A: Kim Dokja</li>\n  <li>B: Yoo Joonghyuk</li>\n  <li>Combo: A and B</li>\n  <li>Exclusive: Extra Kim Dokja Bust</li>\n</ul>")
    expect(plan.translations.to_h { |translation| [ translation["locale"], versions(translation["descriptionHtml"]) ] }).to eq(
      "de" => "<h4>Versionen</h4>\n<ul>\n  <li>A: Kim Dokja</li>\n  <li>B: Yoo Joonghyuk</li>\n  <li>Combo: A und B</li>\n  <li>Exclusive: Extra Kim Dokja Bust</li>\n</ul>",
      "fr" => "<h4>Versions</h4>\n<ul>\n  <li>A: Kim Dokja</li>\n  <li>B: Yoo Joonghyuk</li>\n  <li>Combo: A et B</li>\n  <li>Exclusive: Extra Kim Dokja Bust</li>\n</ul>"
    )
    expect(openai_requests.map { |body| openai_schema(body) }).not_to include("variant_options")
  end

  # The pair's set is the set of all the other values, however the supplier
  # words it: the line names every letter.
  it "explains a set the supplier words with the figures' names or their number" do
    {
      [ "Kim Dokja", "Yoo Joonghyuk", "Kim Dokja & Yoo Joonghyuk" ] => "A and B",
      [ "Kim Dokja", "Yoo Joonghyuk", "Set of two" ] => "A and B",
      [ "Kim Dokja", "Yoo Joonghyuk", "Third", "Kim Dokja, Yoo Joonghyuk & Third" ] => "A, B and C",
      [ "A: Kim Dokja", "B: Yoo Joonghyuk", "C: Kim Dokja & Yoo Joonghyuk" ] => "A and B"
    }.each_with_index do |(figures, set), index|
      prepared = run(listing({ "DLC" => extra }, { "Figure" => figures }, external_id: "set-#{index}", character: "Pair #{index}", title: "【PRE-ORDER】Utopia Studio 1:6 Pair #{index}"))

      expect(editions(prepared).last(2)).to eq([ (figures.size == 4 ? "Exclusive C" : "Exclusive B"), "Exclusive Combo" ]), figures.inspect
      expect(prepared.version_lines_for.to_h).to include("A" => "Kim Dokja", "B" => "Yoo Joonghyuk", "Combo" => set), figures.inspect
      expect(note(prepared)).to be_nil, figures.inspect
    end
  end

  it "explains the set of the richer tier alone, where the regular set is not on offer" do
    product = listing({ "Edition" => %w[Regular Deluxe] }, { "Figure" => %w[Tokomaki Sufolaki Both] }, title: "【PRE-ORDER】Utopia Studio 1:6 Pair", character: "Pair")
    prepared = run(product)
    expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Combo", "Deluxe A", "Deluxe B", "Deluxe Combo" ])

    product.variants.find_by!(variant_key: "v2").destroy
    prepare(prepared.reload)

    expect(prepared.reload.active_variants.map(&:edition)).to match_array([ "Regular A", "Regular B", "Deluxe A", "Deluxe B", "Deluxe Combo" ])
    expect(prepared.reload.version_lines_for).to eq([ %w[A Tokomaki], %w[B Sufolaki], [ "Combo", "A and B" ] ])
  end

  # Nothing names a bare letter: the note says so, and a labelled line of
  # the supplier's description does where there is one.
  it "notes the letters the supplier's words do not name, and takes a labelled line of the description for them" do
    bare = run(listing({ "DLC" => [ "No DLC", "With DLC" ] }, { "Version" => %w[A B A+B] }, external_id: "bare", character: "Pair bare", title: "【PRE-ORDER】Utopia Studio 1:6 Pair bare"))
    expect(editions(bare)).to eq(names)
    expect(bare.version_lines_for).to eq([ [ "Combo", "A and B" ] ])
    expect(note(bare)["detail"]).to start_with("The description does not say what A and B stand for")
    expect(bare.state).to eq("ready")

    described = listing({ "DLC" => [ "No DLC", "With DLC" ] }, { "Version" => %w[A B A+B] }, external_id: "described", character: "Pair described", title: "【PRE-ORDER】Utopia Studio 1:6 Pair described")
    described.update!(description: "A: Kim Dokja with the sword\nB: Yoo Joonghyuk in the black coat")
    prepared = run(described)
    expect(prepared.version_lines_for).to eq([ [ "A", "Kim Dokja with the sword" ], [ "B", "Yoo Joonghyuk in the black coat" ], [ "Combo", "A and B" ] ])
    expect(note(prepared)["detail"]).to start_with("The description does not say what \"Exclusive\" adds")
  end

  # Second review of #116: a letter that is a figure of a tier is never
  # explained by a tier's word. The description labels its lines for the
  # other option with the same letters.
  it "never says a tier's word for the letter of a figure" do
    product = listing({ "Version" => [ "A: Regular", "B: Deluxe" ] }, { "Figure" => %w[A B] }, external_id: "tiers", character: "Pair tiers", title: "【PRE-ORDER】Utopia Studio 1:6 Pair tiers")
    product.update!(description: "A: Regular version\nB: Deluxe version with LED base")
    prepared = run(product)

    expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Deluxe A", "Deluxe B" ])
    expect(prepared.version_lines_for).to be_empty
    expect(note(prepared)["detail"]).to start_with("The description does not say what A and B stand for")

    # A line that names the figure is taken.
    named = listing({ "Version" => [ "A: Regular", "B: Deluxe" ] }, { "Figure" => %w[A B] }, external_id: "named", character: "Pair named", title: "【PRE-ORDER】Utopia Studio 1:6 Pair named")
    named.update!(description: "A: Kim Dokja with the sword\nB: Yoo Joonghyuk, the regressor")
    expect(run(named).version_lines_for).to eq([ [ "A", "Kim Dokja with the sword" ], [ "B", "Yoo Joonghyuk, the regressor" ] ])
  end

  # What an "Exclusive" adds, from the option to the description (owner,
  # 2026-12-23, #117): it follows the supplier's words and the editions.
  describe "the line of an Exclusive" do
    def pair(extra: "Extra Kim Dokja Bust") = listing({ "DLC" => [ "No", extra ] }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] })
    def exclusive(prepared) = prepared.reload.version_lines_for.to_h["Exclusive"]
    def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due?("version_lines")
    def decisions(prepared) = Imports::Decisions.new(prepared.reload, by: "owner@example.com")

    it "follows the supplier's words, and goes with a note where they name no extra any more" do
      product = pair
      prepared = run(product)
      expect(exclusive(prepared)).to eq("Extra Kim Dokja Bust")
      expect(due(prepared)).to be(false)

      with = product.variants.select { |variant| variant.options["DLC"] != "No" }
      with.each { |variant| variant.update!(options: variant.options.merge("DLC" => "Extra Kim Dokja head")) }
      expect(due(prepared)).to be(true)
      prepare(prepared.reload)
      expect(exclusive(prepared)).to eq("Extra Kim Dokja head")

      with.each { |variant| variant.update!(options: variant.options.merge("DLC" => "With DLC")) }
      prepare(prepared.reload)
      expect(editions(prepared)).to eq([ "Regular A", "Regular B", "Exclusive A", "Exclusive B" ])
      expect(prepared.reload.version_lines_for.map(&:first)).to eq(%w[A B])
      # Rather no line than a wrong one: a note asks a person, and nothing waits.
      expect(note(prepared)["detail"]).to eq(
        "The description does not say what \"Exclusive\" adds: the supplier calls the extra \"With DLC\", which names no thing code is sure of. Write the line under \"What the letters stand for\"."
      )
      expect(prepared.state).to eq("ready")
      decisions(prepared).correct_version_lines("Exclusive" => "Extra head")
      prepare(prepared.reload)
      expect(note(prepared)).to be_nil
      decisions(prepared).correct_version_lines("Exclusive" => "")
      prepare(prepared.reload)
      expect(note(prepared)).to be_nil
    end

    it "goes where the supplier offers a second extra: the editions stay, and their words are no longer read as one extra" do
      product = pair
      prepared = run(product)
      create(:product_variant, product: product, variant_key: "v9", name: "Extra sword | Kim Dokja", options: { "DLC" => "Extra sword", "Version" => "Kim Dokja" }, full_price: BigDecimal("400"))
      prepare(prepared.reload)

      expect(editions(prepared)).to match_array([ "Regular A", "Regular B", "Exclusive A", "Exclusive B", nil ])
      expect(exclusive(prepared)).to be_nil
    end

    it "follows a person's editions: gone where Exclusive is no longer the extra's, back once the edition is handed back" do
      prepared = run(pair)
      variant = prepared.variants.find_by!(variant_key: "v0")
      decisions(prepared).correct_variant(variant, { "edition" => "Exclusive C" })
      expect(due(prepared)).to be(true)
      prepare(prepared.reload)
      expect(exclusive(prepared)).to be_nil

      decisions(prepared).unlock("edition", variant: variant.reload)
      prepare(prepared.reload)
      expect(editions(prepared).first).to eq("Regular A")
      expect(exclusive(prepared)).to eq("Extra Kim Dokja Bust")
    end

    it "keeps a person's line, locked alone, whatever the supplier's words are" do
      product = pair
      prepared = run(product)
      decisions(prepared).correct_version_lines("Exclusive" => "with a second bust")
      product.variants.each { |variant| variant.update!(options: variant.options.merge("DLC" => "Extra head")) unless variant.options["DLC"] == "No" }
      prepare(prepared.reload)

      expect(prepared.reload.version_lines_for.to_h).to include("A" => "Kim Dokja", "Exclusive" => "with a second bust")
      expect(prepared.version_lines.select { |row| row.locked?("text") }.map(&:label)).to eq(%w[Exclusive])
    end

    it "is due by itself where only who gave the editions changed" do
      prepared = run(pair)
      expect(due(prepared)).to be(false)

      prepared.variants.where("edition LIKE 'Exclusive%'").each { |variant| variant.update!(field_origins: variant.field_origins.merge("edition" => "manual")) }
      expect(due(prepared)).to be(true)
    end
  end

  it "names what it reads of the pair in the step's input: only where a set is the pair's" do
    with_set = run(listing({ "DLC" => extra }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk", "Set of two" ] }))
    without = run(listing({ "DLC" => extra }, { "Version" => [ "Kim Dokja", "Yoo Joonghyuk" ] }, external_id: "two", character: "Kim Dokja and Yoo Joonghyuk"))
    input = ->(prepared) { Imports::Steps::ExplainVersions.new(Imports::Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)).input }

    expect(input.call(with_set)).to include("pair_sets" => [ "Set of two" ], "extra" => "Extra Kim Dokja Bust")
    expect(input.call(without)).not_to have_key("pair_sets")
    expect(Imports::Pipeline.new(with_set.reload, ai_blocker: nil).due_step).to be_nil
  end
end

# The rule itself (Imports::VersionLines), with the pair it is given.
RSpec.describe Imports::VersionLines, "with two options that are put together (#116)" do
  before do
    store_shop_values(
      editions: [ "Combo", "Exclusive Combo", "Deluxe Combo", "Regular", "Deluxe", "Exclusive" ] + %w[Regular Deluxe Exclusive].product(%w[A B C]).map { |name| name.join(" ") }, colours: %w[Red]
    )
  end

  let(:extra) { [ "No", "Extra bust" ] }

  # held: { [ tier value, figure value ] => edition } of the active
  # variants; figures: every value the listing offers.
  def rule(held, figures, paired: true, title: "Some Studio 1:6 Pair")
    variants = held.each_with_index.map { |((tier, one), edition), index| described_class::Variant.new(variant_key: "v#{index}", edition: edition, options: { "DLC" => tier, "Figure" => one }) }
    offered = extra.product(figures).map { |tier, one| { "DLC" => tier, "Figure" => one } }
    pair = Imports::VariantPair.new(options: { "DLC" => extra, "Figure" => figures }, title: title, values: Imports::ShopValues.new)
    expect(pair).to be_read
    described_class.new(variants: variants, description: Imports::ListingDescription.new(""), offered: offered, pair: (pair if paired))
  end

  def held(figures, letters)
    extra.zip(%w[Regular Exclusive]).flat_map do |tier, name|
      figures.map { |one| [ [ tier, one ], letters[one] ? "#{name} #{letters[one]}" : (name == "Regular" ? "Combo" : "Exclusive Combo") ] }
    end.to_h
  end

  def texts(rule) = rule.lines.to_h { |line| [ line.label, line.text ] }

  # The rule changed with the pair's set and the set of a richer tier: its
  # version is part of the step's input, so that lettered products get
  # their lines again, by code.
  # A bare letter of one option alone keeps the line it had: the guard is
  # for a letter that is a figure of a tier.
  it "keeps a tier's word as the line of a letter that is no figure of a tier" do
    alone = [ %w[A v0], %w[B v1] ].map { |letter, key| described_class::Variant.new(variant_key: key, edition: letter, options: { "Version" => letter }) }
    expect(texts(described_class.new(variants: alone, description: Imports::ListingDescription.new("A: Regular version\nB: Deluxe version with LED base"))))
      .to eq("A" => "Regular version", "B" => "Deluxe version with LED base")
  end

  # A value that may state another letter than its variant holds is not
  # taken apart, in any form; nor one with a capital alone in a form that
  # is not read: nothing says whose letter it is ("A: Yoo ( B)").
  it "says no words of a value that may state another letter, or a letter in a form that is not read" do
    words = lambda do |value, letter|
      variants = [ [ value, letter, "v0" ], [ "Other", "Z", "v1" ] ].map { |text, edition, key| described_class::Variant.new(variant_key: key, edition: edition, options: { "Version" => text }) }
      texts(described_class.new(variants: variants, description: Imports::ListingDescription.new("")))[letter]
    end

    { [ "Yoo (Ver. B)", "A" ] => nil, [ "Yoo (Ver. B)", "B" ] => nil, [ "Type B: Yoo", "A" ] => nil, [ "Type B: Yoo", "B" ] => nil, [ "Type-B", "B" ] => nil, [ "(B) Yoo", "A" ] => nil,
      [ "Yoo (B)", "A" ] => nil, [ "B_Yoo", "A" ] => nil, [ "Mr. X", "A" ] => nil, [ "E.T", "E" ] => nil,
      [ "(B) Yoo", "B" ] => "Yoo", [ "Yoo (B)", "B" ] => "Yoo", [ "B_Yoo", "B" ] => "Yoo", [ "Monkey D. Luffy", "A" ] => "Monkey D. Luffy", [ "D'Artagnan", "A" ] => "D'Artagnan",
      [ "Kim Dokja", "A" ] => "Kim Dokja" }.each do |(value, letter), text|
      expect(words.call(value, letter)).to eq(text), "#{value} as #{letter}"
    end
  end

  it "lists every letter a value may state: the one of its form, and each capital that stands alone" do
    {
      "(B) Yoo" => %w[B], "Yoo (B)" => %w[B], "[B] Yoo" => %w[B], "B_Yoo" => %w[B], "B：Yoo" => %w[B], "Type-B" => %w[B], "Type B: Yoo" => %w[B], "Yoo (Ver. B)" => %w[B],
      "b) Yoo" => %w[B], "Type B" => %w[B], "B.Yoo" => %w[B], "Mr. X" => %w[X], "E.T" => %w[E T], "A (with B)" => %w[A B], "Monkey D. Luffy" => %w[D],
      "Kim Dokja" => [], "D'Artagnan" => [], "O’Brien" => [], "A2" => [], "2B" => [], "KIM" => [], "" => []
    }.each do |value, letters|
      expect(described_class.letters_in(value)).to eq(letters), value
    end
    expect(described_class.letters_in(nil)).to eq([])
    expect(described_class.letters_in("  Yoo   (B) ")).to eq(%w[B])
    expect(described_class.letters_in(" b)  Yoo ")).to eq(%w[B])
  end

  it "leaves the initial of a name out where it is asked to: a capital with a full stop between two words" do
    expect(described_class.without_initials("Monkey D. Luffy")).to eq("Monkey Luffy")
    expect(described_class.without_initials("Trafalgar D. Water Law and Portgas D. Ace")).to eq("Trafalgar Water Law and Portgas Ace")
    [ "D. Luffy", "Monkey D Luffy", "Monkey D. L", "Monkey d. Luffy", "Monkey D.Luffy", "Monkey (D.) Luffy", "Type-B. Yoo" ].each do |value|
      expect(described_class.without_initials(value)).to eq(value), value
    end
    expect(described_class.without_initials("Monkey D. Luffy") { |name| name == "Monkey D. Luffy" }).to eq("Monkey Luffy")
    expect(described_class.without_initials("Monkey D. Luffy") { false }).to eq("Monkey D. Luffy")
    expect(described_class.without_initials(nil)).to eq("")
  end

  it "has a version of its own for the rule with the pair" do
    expect(described_class::VERSION).to eq("2026-12-24.4")
  end

  it "takes the set of a richer tier for a set, under the label of Combo, and no other edition that ends so" do
    expect([ "Exclusive Combo", "Deluxe Combo", "exclusive  combo", "Deluxe Combo (both)", "Combo", "Combo (Exclusive)" ].map { |edition| described_class.set?(edition) }).to all(be(true))
    expect([ "Regular Combo", "Naughty Combo", "Exclusive Combination", "Exclusive", "Exclusive A", "The Exclusive Combo" ].map { |edition| described_class.set?(edition) }).to all(be(false))
    expect(described_class.labels([ "Regular A", "Regular B", "Deluxe Combo" ])).to eq(%w[A B Combo])
    expect(described_class.letter_of("Exclusive Combo")).to be_nil

    variants = [ "Regular A", "Exclusive A", "Combo", "Exclusive Combo" ].each_with_index.map { |edition, index| described_class::Variant.new(variant_key: "v#{index}", edition: edition, options: {}) }
    expect(described_class.holders(variants, "Combo")).to eq(%w[v2 v3])
    expect(described_class.new(variants: variants, description: Imports::ListingDescription.new("")).labelled.map(&:variant_key)).to eq(%w[v0 v1 v2 v3])
  end

  it "knows the members of the pair's set, however it is worded, and of no set without the pair" do
    [ "Tokomaki & Sufolaki", "Set of two", "Sufolaki x Tokomaki", "Both" ].each do |set|
      figures = [ "Tokomaki", "Sufolaki", set ]
      found = rule(held(figures, "Tokomaki" => "A", "Sufolaki" => "B"), figures)

      expect(found).to be_paired
      expect(found.pair_sets).to eq([ set ])
      expect(texts(found)).to eq("A" => "Tokomaki", "B" => "Sufolaki", "Combo" => "A and B"), set
      expect(found.lines.last.details).to eq("option" => "Figure", "value" => set, "members" => %w[A B])
    end

    figures = [ "Tokomaki", "Sufolaki", "Tokomaki & Sufolaki" ]
    alone = rule(held(figures, "Tokomaki" => "A", "Sufolaki" => "B"), figures, paired: false)
    expect(alone).not_to be_paired
    expect(alone.pair_sets).to be_nil
    expect(texts(alone)).to eq("A" => "Tokomaki", "B" => "Sufolaki")
  end

  it "names three members, and none where a figure the listing offers has no letter among the variants" do
    figures = [ "Tokomaki", "Sufolaki", "Third", "Set of three" ]
    all = held(figures, "Tokomaki" => "A", "Sufolaki" => "B", "Third" => "C")
    expect(texts(rule(all, figures))).to include("Combo" => "A, B and C")

    # "Third" is left out by the import: the set names a figure no variant offers.
    expect(texts(rule(all.reject { |(_tier, one), _edition| one == "Third" }, figures))).to eq("A" => "Tokomaki", "B" => "Sufolaki")
    # One figure alone beside the set: no "Combo: A".
    expect(texts(rule(all.select { |(_tier, one), _edition| [ "Tokomaki", "Set of three" ].include?(one) }, figures))).to eq("A" => "Tokomaki")
  end

  # What the rule is given as the pair (VariantProposal#word_pair): the two
  # options as the words read them, or nothing.
  it "is given a pair only where the two options are read as one, with a reading of the shop" do
    row = Struct.new(:variant_key, :name, :options)
    pair = lambda do |tier, which, values = Imports::ShopValues.new|
      listed = tier.values.first.product(which.values.first).each_with_index.map { |(one_tier, one), index| row.new("v#{index}", "#{one_tier} | #{one}", { tier.keys.first => one_tier, which.keys.first => one }) }
      Imports::VariantProposal.new(values: values, listed: listed, prepared: [], title: "Some Studio 1:6 Pair").word_pair
    end

    expect(pair.call({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki Both] })).to have_attributes(read?: true, which: "Figure")
    expect(pair.call({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki All] })).to be_nil
    expect(pair.call({ "DLC" => extra }, { "Pose" => %w[Tokomaki Sufolaki] })).to be_nil
    expect(pair.call({ "Edition" => %w[Regular Deluxe] }, { "Colour" => %w[Red Blue] })).to be_nil

    ShopReference.delete_all
    expect(Imports::ShopValues.new).not_to be_read
    expect(pair.call({ "DLC" => extra }, { "Figure" => %w[Tokomaki Sufolaki Both] })).to be_nil
  end

  it "does not follow the pair where another option tells the letters apart, or a set is not the pair's" do
    figures = [ "Tokomaki", "Sufolaki", "Set of two" ]
    # The letters follow the tier option here (a person's editions): no option of the pair's.
    crossed = { [ "No", "Tokomaki" ] => "Regular A", [ "Extra bust", "Sufolaki" ] => "Regular B", [ "No", "Set of two" ] => "Combo" }
    found = rule(crossed, figures)
    expect(found.option).to be_nil
    expect(found).not_to be_paired
    expect(found.lines).to be_empty

    by_tier = rule({ [ "No", "Tokomaki" ] => "Regular A", [ "Extra bust", "Tokomaki" ] => "Regular B" }, figures)
    expect(by_tier.option).to eq("DLC")
    expect(by_tier).not_to be_paired
    expect(by_tier.pair_sets).to be_nil

    # A set a person put on a figure's variant is not the pair's set.
    mine = held(figures, "Tokomaki" => "A", "Sufolaki" => "B").merge([ "No", "Set of two" ] => "Regular C", [ "Extra bust", "Set of two" ] => "Exclusive C", [ "No", "Sufolaki" ] => "Combo", [ "Extra bust", "Sufolaki" ] => "Exclusive Combo")
    found = rule(mine, figures)
    expect(found.pair_sets).to be_nil
    expect(texts(found)).not_to have_key("Combo")
  end
end

# What an "Exclusive" adds that comes from an extra (owner, 2026-12-23, #117
# on question 1 of #116): "Exclusive: Extra Kim Dokja Bust", beside the lines
# of A and B.
RSpec.describe Imports::VersionLines, "the line of an Exclusive that comes from an extra" do
  before do
    store_shop_values(
      editions: [ "Combo", "Exclusive Combo", "Regular", "Deluxe", "Exclusive", "Naughty" ] + %w[Regular Deluxe Exclusive].product(%w[A B C]).map { |name| name.join(" ") }, colours: %w[Red]
    )
  end

  # editions: { [ tier value, figure value ] => [ edition, origin ] or an edition the rule gave }.
  def rule(editions, tier: [ "No", "Extra Kim Dokja Bust" ], option: "DLC", figures: [ "Kim Dokja", "Yoo Joonghyuk" ], pair: true, supplier: [], description: "")
    variants = editions.each_with_index.map do |((one_tier, one), edition), index|
      name, origin = Array(edition)
      described_class::Variant.new(variant_key: "v#{index}", edition: name, options: { option => one_tier, "Figure" => one }, origin: origin || "derived")
    end
    read = Imports::VariantPair.new(options: { option => tier, "Figure" => figures }, title: "Some Studio 1:6 Pair", values: Imports::ShopValues.new)
    described_class.new(
      variants: variants, description: Imports::ListingDescription.new(description), offered: tier.product(figures).map { |one_tier, one| { option => one_tier, "Figure" => one } },
      supplier: supplier, pair: (read if pair && read.read?)
    )
  end

  # The editions the rule gives: Regular without the extra, Exclusive with it.
  def given(without, with, figures = [ "Kim Dokja", "Yoo Joonghyuk" ])
    [ [ without, "Regular" ], [ with, "Exclusive" ] ].flat_map { |value, tier| figures.zip(%w[A B]).map { |one, letter| [ [ value, one ], "#{tier} #{letter}" ] } }.to_h
  end

  def words(with, without: "No", **options) = rule(given(without, with), tier: [ without, with ], **options).lines.to_h { |line| [ line.label, line.text ] }["Exclusive"]

  it "says the supplier's own words for the extra, after the letters and the set, from the option they are in" do
    editions = given("No", "Extra Kim Dokja Bust").merge([ "No", "Both" ] => "Combo", [ "Extra Kim Dokja Bust", "Both" ] => "Exclusive Combo")
    found = rule(editions, figures: [ "Kim Dokja", "Yoo Joonghyuk", "Both" ])

    expect(found.labels).to eq(%w[A B Combo Exclusive])
    expect(found.lines.map { |line| [ line.label, line.text ] }).to eq([ [ "A", "Kim Dokja" ], [ "B", "Yoo Joonghyuk" ], [ "Combo", "A and B" ], [ "Exclusive", "Extra Kim Dokja Bust" ] ])
    expect(found.lines.last).to have_attributes(source: "option", origin: "supplier", details: { "option" => "DLC", "value" => "Extra Kim Dokja Bust" })
    expect(found.missing).to be_empty
  end

  it "keeps the words as they are, but for the filler words" do
    {
      "Extra bust" => "Extra bust", "Bonus head ver." => "Bonus head", "With extra head" => "With extra head", "DLC Kim Dokja bust" => "DLC Kim Dokja bust",
      "Extra head and sword" => "Extra head and sword", "add-on sword" => "add-on sword"
    }.each { |value, text| expect(words(value)).to eq(text), value }
  end

  # The positive rule (#117, review of 2026-12-24): a line only where the
  # words end with a thing of the closed list.
  it "says what the extra is for each thing of the list, and nothing where the words do not end with one" do
    things = %w[
      statue figure figurine chibi bust busts head heads headsculpt sculpt sculpts body bodies face faces faceplate faceplates hand hands arm arms leg legs hair wig
      base bases stand stands pedestal platform backdrop background diorama throne weapon weapons sword swords blade blades katana dagger spear axe scythe bow gun guns rifle staff shield
      cape capes cloak coat jacket robe scarf mask masks helmet helmets hat crown glasses horns wing wings tail tails armor armour outfit outfits clothes dress skirt kimono uniform swimsuit bikini
      effect effects flame flames aura light lights lighting lamp led print prints poster posters card cards plaque nameplate badge keychain sticker stickers artbook
    ]
    expect(described_class::THINGS).to match_array(things)
    things.each { |thing| expect(words("Extra Kim Dokja #{thing}")).to eq("Extra Kim Dokja #{thing}"), thing }

    [ "Extra set", "Bonus content pack", "Extra Kim Dokja", "Bonus accessories", "Extra bust of Kim", "Extra bust thirty", "Bonus surprise box", "Extra smile", "Bonus 胸像 bust", "Бонус Extra bust" ].each { |value| expect(words(value)).to be_nil, value }
  end

  it "says nothing with a word of the trade anywhere, though the words end with a thing: each word of the list" do
    trade = %w[
      fee fees charge charges charged surcharge pay paid buy buyer buyers order orders ordered purchase purchased purchases customer customers worth value valued
      usd dollar dollars eur euro euros gbp pound pounds cny rmb yuan jpy yen tba tbd tbc announced announcement soon coming later unknown random mystery surprise blind
      for from if when every each any all our your you while supplies supply last lasts quantities first contact ask details please read see description page picture pictures photo photos image images link
    ]
    expect(described_class::TRADE_TALK).to match_array(trade)
    trade.each { |word| expect(words("Extra #{word} bust")).to be_nil, word }

    [
      "Extra fee", "Extra charge", "Extra bust fifty usd", "Extra bust worth fifty dollars", "Bonus TBA", "Bonus TBD", "Bonus to be announced", "Bonus coming soon", "Extra bust while supplies last",
      "Bonus bust for first orders", "Extra bust with purchase", "Bonus: contact us for details", "Extra: please read description", "Bonus, see pictures", "Bonus for the statue"
    ].each { |value| expect(words(value)).to be_nil, value }
  end

  # A person then writes the line; the step notes it.
  it "says which words of the supplier for the extra no line was made of" do
    expect(rule(given("No", "Extra fee"), tier: [ "No", "Extra fee" ]).unnamed_extra).to eq("Extra fee")
    expect(rule(given("No", "Extra bust"), tier: [ "No", "Extra bust" ]).unnamed_extra).to be_nil
    expect(rule(given("Regular", "EX"), tier: %w[Regular EX], option: "Edition").unnamed_extra).to be_nil
  end

  it "says nothing where the words name no extra" do
    [
      "Yes", "DLC", "With DLC", "Extra", "With bonus", "Add-on", "The DLC", "Bonus included", "Extra include", "DLC includes", "DLC including", "Bonus item", "Extra items", "Bonus gift",
      "Bonus gifts", "Extra part", "Extra parts", "DLC content", "Extra contents", "DLC and bonus", "DLC version", "Extra A"
    ].each do |value|
      expect(rule(given("No", value), tier: [ "No", value ]).lines.map(&:label)).to eq(%w[A B]), value
    end
  end

  it "says nothing that a line may not say, and nothing with a word for a tier" do
    [ "Extra limited bust", "Bonus store exclusive bust", "Extra #{'very ' * 16}long bust", "Extra deposit bust", "Bonus Deluxe bust", "Extra EX head", "Bonus head from Fanatic" ].each do |value|
      expect(words(value, supplier: [ "Fanatic" ])).to be_nil, value
    end
  end

  it "says nothing where the supplier words the tiers itself, offers another number of choices, or offers no second option" do
    worded = rule(given("Regular", "EX"), tier: %w[Regular EX], option: "Edition")
    expect(worded.pair_sets).to be_nil
    expect(worded.extra).to be_nil
    expect(worded.lines.map(&:label)).to eq(%w[A B])

    choices = rule(given("No", "Extra bust"), tier: [ "No", "Extra bust", "Extra head" ])
    expect(choices.extra).to be_nil
    expect(rule(given("No", "Extra bust"), tier: [ "No", "Extra bust" ], pair: false).extra).to be_nil

    alone = described_class::Variant.new(variant_key: "v0", edition: "Exclusive", options: { "DLC" => "Extra bust" }, origin: "supplier")
    expect(described_class.new(variants: [ alone ], description: Imports::ListingDescription.new("")).lines).to be_empty
  end

  it "says nothing where a person means something else by the word, or set every edition" do
    extra = [ "Extra Kim Dokja Bust", "Yoo Joonghyuk" ]
    given = given("No", "Extra Kim Dokja Bust")

    # On a variant without the extra, whatever the form.
    [ "Exclusive C", "Exclusive", "Combo (Exclusive)" ].each do |edition|
      expect(rule(given.merge([ "No", "Yoo Joonghyuk" ] => [ edition, "manual" ])).extra).to be_nil, edition
    end
    expect(rule(given.transform_values { |edition| [ edition, "manual" ] }).extra).to be_nil
    expect(rule(given.transform_values { |edition| edition.sub("Exclusive", "Deluxe") }).labels).to eq(%w[A B])
    # Another edition for one variant with the extra: what the others add is as true as before.
    expect(rule(given.merge(extra => [ "Deluxe B", "manual" ])).extra).to eq("Extra Kim Dokja Bust")
    expect(rule(given.merge(extra => [ "Exclusive C", "manual" ])).extra).to eq("Extra Kim Dokja Bust")
  end

  # No letter, no label: there is no field a note could send a person to.
  it "reads no extra where no letter stands with the Exclusive" do
    found = rule(given("No", "Extra fee").transform_values { |edition| edition.split.first }, tier: [ "No", "Extra fee" ])

    expect(found.labels).to be_empty
    expect([ found.extra, found.unnamed_extra ]).to eq([ nil, nil ])
  end

  it "has the label where a letter or the set stands with the tier, held by every variant of the tier" do
    expect(described_class.labels([ "Regular A", "Exclusive A" ])).to eq(%w[A Exclusive])
    expect(described_class.labels([ "A", "Exclusive Combo" ])).to eq(%w[A Combo Exclusive])
    expect(described_class.labels([ "A", "Combo (Exclusive)" ])).to eq(%w[A Combo Exclusive])
    expect(described_class.labels([ "A", "Exclusive" ])).to eq(%w[A])
    expect(described_class.labels([ "Regular A", "Deluxe Combo" ])).to eq(%w[A Combo])
    expect(described_class.labels([ "Exclusive", "Regular" ])).to eq([])

    held = [ "Exclusive A", "Regular A", "Exclusive Combo", "Exclusive", "Combo (Exclusive)", "Combo" ].each_with_index.map { |edition, index| described_class::Variant.new(variant_key: "v#{index}", edition: edition, options: {}) }
    expect(described_class.holders(held, "Exclusive")).to eq(%w[v0 v2 v3 v4])
  end
end
