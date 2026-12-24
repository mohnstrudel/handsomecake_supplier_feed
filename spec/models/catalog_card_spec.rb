require "rails_helper"

# A card of the supplier's catalogue: when it counts as listed, and when a
# listing may be called "not on the catalogue" (#114, part 2).
RSpec.describe CatalogCard do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 23, 10) }

  around { |example| travel_to(now) { example.run } }

  def complete(ago) = create(:catalog_walk, :complete, supplier: supplier, started_at: ago.ago - 5.hours, completed_at: ago.ago)
  def card(walk, id, **attributes) = create(:catalog_card, walk: walk, external_id: id.to_s, **attributes)

  describe ".listed" do
    it "is a card a complete walk of the last 30 days saw" do
      recent = card(complete(29.days), 1)
      card(complete(31.days), 2)

      expect(described_class.listed).to eq([ recent ])
    end

    it "is no card that only an unfinished walk saw" do
      card(create(:catalog_walk, supplier: supplier), 1)

      expect(described_class.listed).to be_empty
    end

    it "stays a card that a later, unfinished walk saw again" do
      seen = card(complete(3.days), 1)
      seen.update!(last_seen_walk: create(:catalog_walk, supplier: supplier), last_seen_at: now)

      expect(described_class.listed).to eq([ seen ])
    end
  end

  describe ".absent?" do
    it "cannot be said without two complete walks of the last 30 days" do
      expect(described_class.absent?(supplier, "1", known_since: 1.year.ago)).to be_nil

      card(complete(2.days), 2)
      expect(described_class.absent?(supplier, "1", known_since: 1.year.ago)).to be_nil

      complete(31.days)
      expect(described_class.absent?(supplier, "1", known_since: 1.year.ago)).to be_nil
    end

    it "is said of a listing an earlier walk kept a card of, which neither of the two latest complete walks saw" do
      card(complete(20.days), 1)
      complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "1")).to be(true)
      expect(described_class.absent?(supplier, 1)).to be(true)
    end

    # The review's case: walks see 1 to 100, then 101 appears.
    it "is not said of a listing that has no card and that nothing shows to be older than the two walks: it may be new" do
      complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "101")).to be_nil
      # A low ID is no evidence either: the supplier may have begun the listing long ago and published it now.
      expect(described_class.absent?(supplier, "3")).to be_nil
    end

    it "is said of a listing the caller knows to be older than the two walks, and of no listing known only since" do
      older = complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "7", known_since: older.started_at - 1.second)).to be(true)
      # Published while the older walk read, or between the two: one walk may have passed its place already.
      expect(described_class.absent?(supplier, "7", known_since: older.started_at)).to be_nil
      expect(described_class.absent?(supplier, "7", known_since: older.completed_at - 1.minute)).to be_nil
      expect(described_class.absent?(supplier, "7", known_since: 5.days.ago)).to be_nil
      expect(described_class.absent?(supplier, "7", known_since: 1.hour.ago)).to be_nil
    end

    it "takes the card's first sighting or what the caller knows, whichever is earlier" do
      older = complete(9.days)
      complete(2.days)
      kept = card(complete(20.days), 1)
      kept.update_columns(created_at: older.started_at + 1.hour, last_seen_at: older.started_at - 1.hour)

      expect(described_class.absent?(supplier, "1")).to be_nil
      expect(described_class.absent?(supplier, "1", known_since: 1.year.ago)).to be(true)
    end

    it "cannot be said without an ID" do
      card(complete(20.days), 1)
      complete(9.days)
      complete(2.days)

      [ nil, "", "  " ].each { |id| expect(described_class.absent?(supplier, id, known_since: 1.year.ago)).to be_nil }
    end

    it "is not said of a listing one of the two saw" do
      older = complete(9.days)
      newer = complete(2.days)
      card(older, 1)
      card(newer, 2)

      expect(described_class.absent?(supplier, "1")).to be(false)
      expect(described_class.absent?(supplier, "2")).to be(false)
    end

    it "counts a card as seen by the older walk from the moment that walk began, not from its end" do
      before_them = complete(20.days)
      older = complete(9.days)
      complete(2.days)
      first = card(before_them, 1)
      last = card(before_them, 2)
      # The older walk saw the one on its first page, minutes after it began, and the other was last seen just before.
      first.update_columns(last_seen_walk_id: older.id, last_seen_at: older.started_at + 1.minute)
      last.update_columns(last_seen_at: older.started_at - 1.minute)

      expect(described_class.absent?(supplier, "1")).to be(false)
      expect(described_class.absent?(supplier, "2")).to be(true)
    end

    it "is not said of a listing an unfinished walk has seen since" do
      card(complete(20.days), 1).update!(last_seen_walk: create(:catalog_walk, supplier: supplier), last_seen_at: now)
      complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "1")).to be(false)
    end

    it "cannot be said where one of the two walks read a card it could not keep, or was never told how many listings there are" do
      card(complete(40.days), 1)
      first = complete(9.days)
      second = complete(2.days)
      expect(described_class.absent?(supplier, "1")).to be(true)

      second.update!(cards_not_kept: 1)
      expect(described_class.absent?(supplier, "1")).to be_nil

      second.update!(cards_not_kept: 0)
      first.update!(stated_total: nil)
      expect(described_class.absent?(supplier, "1")).to be_nil
    end

    it "is said of one supplier's listing, whatever another's catalogue shows" do
      complete(9.days)
      complete(2.days)
      other = create(:supplier)
      create(:catalog_card, walk: create(:catalog_walk, :complete, supplier: other), external_id: "1")

      expect(described_class.absent?(supplier, "1", known_since: 1.year.ago)).to be(true)
      expect(described_class.absent?(other, "1", known_since: 1.year.ago)).to be_nil
    end
  end

  it "may lack an address: a card whose link is not a listing's is kept by its ID" do
    expect(card(complete(1.day), 1, url: nil)).to be_persisted
  end

  it "says what its button says, and nothing where the button does not say it" do
    walk = complete(1.day)

    expect(card(walk, 1, button: "add_to_cart")).to have_attributes(buyable?: true, sold_out?: false)
    expect(card(walk, 2, button: "out_of_stock")).to have_attributes(buyable?: false, sold_out?: true)
    expect(card(walk, 3, button: "choose_options")).to have_attributes(buyable?: false, sold_out?: false)
    expect(card(walk, 4, button: nil)).to have_attributes(buyable?: false, sold_out?: false)
  end

  it "takes no kind and no button outside the three and the two, in the model and in the database" do
    walk = complete(1.day)

    expect(build(:catalog_card, walk: walk, kind: "closed")).not_to be_valid
    expect(build(:catalog_card, walk: walk, button: "notify_me")).not_to be_valid
    expect { card(walk, 1).update_columns(kind: "closed") }.to raise_error(ActiveRecord::StatementInvalid, /catalog_cards_kind_known/)
  end

  it "is one row per listing of a supplier" do
    walk = complete(1.day)
    card(walk, 1)

    expect { card(walk, 1) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "is never deleted" do
    kept = card(complete(1.day), 1)

    expect { kept.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(described_class.exists?(kept.id)).to be(true)
  end
end
