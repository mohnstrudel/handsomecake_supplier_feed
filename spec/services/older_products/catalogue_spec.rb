require "rails_helper"

# The supplier's catalogue as the comparison with the shop's older products
# reads it (#51): whether there is a basis, which cards the catalogue shows,
# and which studios it has ever shown. Made-up titles.
RSpec.describe OlderProducts::Catalogue do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 24, 10) }

  around { |example| travel_to(now) { example.run } }

  def catalogue = described_class.new(supplier)

  describe "the basis" do
    it "is two complete walks of the last 30 days, and nothing less" do
      expect(catalogue).to have_attributes(basis?: false, older: nil, newer: nil, since: nil, holds_until: nil)

      create(:catalog_walk, :complete, supplier: supplier, started_at: 3.days.ago, completed_at: 3.days.ago + 5.hours)
      create(:catalog_walk, supplier: supplier, started_at: 1.day.ago)
      expect(catalogue.basis?).to be(false)
      expect(catalogue.complete_walks.size).to eq(1)
      expect(catalogue.unfinished).to be_present
    end

    it "names both walks, since when a card counts as shown, and until when it holds" do
      older, newer = catalogue_walks(supplier)

      expect(catalogue).to have_attributes(basis?: true, older: older, newer: newer, since: older.started_at, holds_until: older.completed_at + 30.days)
      expect(catalogue.unfinished).to be_nil
    end

    it "is gone once the older walk is more than 30 days old" do
      catalogue_walks(supplier, older: 30.days.ago - 5.hours + 1.minute, newer: 2.days.ago)
      expect(catalogue.basis?).to be(true)

      travel 2.minutes
      expect(described_class.new(supplier).basis?).to be(false)
    end

    it "is not borne by a walk that was told no total, or that read a card it could not keep" do
      older, newer = catalogue_walks(supplier)
      newer.update_columns(cards_not_kept: 1)
      expect(catalogue.basis?).to be(false)

      newer.update_columns(cards_not_kept: 0)
      older.update_columns(stated_total: nil)
      expect(catalogue.basis?).to be(false)
    end
  end

  describe "the cards" do
    let(:walks) { catalogue_walks(supplier) }
    let(:before) { create(:catalog_walk, :complete, supplier: supplier, started_at: 20.days.ago, completed_at: 20.days.ago + 5.hours) }

    it "are those one of the two walks, or anything since the older began, saw; a card seen before only is gone" do
      older, newer = walks
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 1, walk: newer)
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", id: 2, walk: older)
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Orrin", id: 3, walk: before)
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Vale", id: 4, walk: create(:catalog_walk, supplier: supplier, started_at: 2.hours.ago))
      catalogue_card("【PRE-ORDER】Other Works 1:6 Mira", id: 5, walk: newer)

      expect(catalogue.cards(%w[nimbus]).map(&:external_id)).to eq(%w[1 2 4])
      expect(catalogue.cards(%w[nimbus other]).map(&:external_id)).to eq(%w[1 2 4 5])
      expect(catalogue.cards(%w[nimbus nimbusstudio]).map(&:external_id)).to eq(%w[1 2 4])
      expect([ catalogue.card("1")&.title, catalogue.card(2)&.external_id, catalogue.card("3"), catalogue.card("9") ]).to eq([ "【PRE-ORDER】Nimbus Studio 1:6 Mira", "2", nil, nil ])
    end

    it "takes a card seen at the very moment the older walk began for shown, and one seen a second before for gone" do
      older, = walks
      catalogue_card("Nimbus Studio Mira", id: 1, walk: before, last_seen_at: older.started_at)
      catalogue_card("Nimbus Studio Tavi", id: 2, walk: before, last_seen_at: older.started_at - 1.second)

      expect(catalogue.cards(%w[nimbus]).map(&:external_id)).to eq(%w[1])
    end

    it "knows a studio a walk ever kept a card of, also where the catalogue shows none of it now" do
      walks
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Orrin", id: 3, walk: before)

      expect([ catalogue.known?("nimbus"), catalogue.known?("nimbusstudio"), catalogue.known?("other"), catalogue.cards(%w[nimbus]) ]).to eq([ true, false, false, [] ])
    end

    it "shows no card without a basis, and still knows the studios" do
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 1, walk: create(:catalog_walk, :complete, supplier: supplier, started_at: 2.days.ago, completed_at: 1.day.ago))

      expect([ catalogue.cards(%w[nimbus]), catalogue.card("1"), catalogue.known?("nimbus") ]).to eq([ [], nil, true ])
    end

    it "reads the cards of its own supplier only" do
      other = create(:supplier)
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 1, walk: catalogue_walks(other).last)
      walks

      expect([ catalogue.cards(%w[nimbus]), catalogue.known?("nimbus") ]).to eq([ [], false ])
    end
  end

  describe "the studios a person chooses from" do
    it "are named as most of their titles write them, with the cards shown and when the first was seen, by their names" do
      older, newer = catalogue_walks(supplier)
      before = create(:catalog_walk, :complete, supplier: supplier, started_at: 40.days.ago, completed_at: 40.days.ago + 5.hours)
      catalogue_card("【PRE-ORDER】NIMBUS studio 1:6 Tavi", id: 1, walk: before)
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 2, walk: older)
      catalogue_card("【IN-STOCK】Nimbus Studio 1:4 Mira", id: 3, walk: newer)
      catalogue_card("【PRE-ORDER】Bell Works 1:6 Kal", id: 4, walk: before)
      catalogue_card("【PRE-ORDER】Nameless Mira", id: 5, walk: newer)
      found = catalogue.studios

      expect(found.values.map { |studio| [ studio.key, studio.name, studio.cards ] }).to eq([ [ "bellworks", "Bell Works", 0 ], [ "nimbus", "Nimbus Studio", 2 ] ])
      expect(found["nimbus"].first_seen_at).to eq(before.completed_at)
      expect([ before, older, newer ].map { |walk| catalogue.met_since(walk.completed_at).map(&:external_id) }).to eq([ %w[2 3 5], %w[3 5], [] ])
      expect([ catalogue.naming("nimbus").external_id, catalogue.naming("mira").external_id, catalogue.naming("kal"), catalogue.naming("") ]).to match([ "2", "2", nil, nil ])
      expect(found.keys).to all(satisfy { |key| catalogue.known?(key) })
    end
  end

  describe ".of_shop" do
    it "is the catalogue of the one active supplier" do
      catalogue_walks(supplier)

      expect(described_class.of_shop).to have_attributes(supplier: supplier, basis?: true)
    end

    it "compares with nothing where no supplier is active, or several are" do
      catalogue_walks(supplier)
      second = create(:supplier)
      expect(described_class.of_shop).to have_attributes(supplier: nil, basis?: false, complete_walks: [], unfinished: nil)
      expect(described_class.of_shop.cards(%w[nimbus])).to eq([])

      second.update!(active: false)
      expect(described_class.of_shop.supplier).to eq(supplier)

      supplier.update!(active: false)
      expect(described_class.of_shop).to have_attributes(supplier: nil, basis?: false)
      expect(described_class.of_shop.known?("nimbus")).to be(false)
    end
  end

  it "writes nothing" do
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 1, walk: catalogue_walks(supplier).last)
    before = [ CatalogCard, CatalogWalk ].map { |model| model.order(:id).map(&:attributes) }

    described_class.of_shop.then { |read| [ read.cards(%w[nimbus]), read.card("1"), read.known?("nimbus"), read.complete_walks, read.unfinished ] }

    expect([ CatalogCard, CatalogWalk ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
  end
end
