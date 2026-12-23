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
      expect(described_class.absent?(supplier, "1")).to be_nil

      card(complete(2.days), 2)
      expect(described_class.absent?(supplier, "1")).to be_nil

      complete(31.days)
      expect(described_class.absent?(supplier, "1")).to be_nil
    end

    it "is said of a listing neither of the two latest complete walks saw" do
      before_them = complete(20.days)
      card(before_them, 1)
      complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "1")).to be(true)
      expect(described_class.absent?(supplier, 99)).to be(true)
    end

    it "is not said of a listing one of the two saw" do
      older = complete(9.days)
      newer = complete(2.days)
      card(older, 1)
      card(newer, 2)

      expect(described_class.absent?(supplier, "1")).to be(false)
      expect(described_class.absent?(supplier, "2")).to be(false)
    end

    it "is not said of a listing an unfinished walk has seen since" do
      card(complete(20.days), 1).update!(last_seen_walk: create(:catalog_walk, supplier: supplier), last_seen_at: now)
      complete(9.days)
      complete(2.days)

      expect(described_class.absent?(supplier, "1")).to be(false)
    end

    it "is said of one supplier's listing, whatever another's catalogue shows" do
      complete(9.days)
      complete(2.days)
      other = create(:supplier)
      create(:catalog_card, walk: create(:catalog_walk, :complete, supplier: other), external_id: "1")

      expect(described_class.absent?(supplier, "1")).to be(true)
      expect(described_class.absent?(other, "1")).to be_nil
    end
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
