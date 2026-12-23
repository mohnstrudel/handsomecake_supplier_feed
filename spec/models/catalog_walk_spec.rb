require "rails_helper"

# A walk of the supplier's catalogue: what a person may do with it, and when
# "not on the catalogue" has a basis (#114, part 2).
RSpec.describe CatalogWalk do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 23, 10) }

  around { |example| travel_to(now) { example.run } }

  describe ".start!" do
    it "opens a walk that has read nothing, and says who started it" do
      walk = described_class.start!(supplier, by: " owner ")

      expect(walk).to have_attributes(status: "open", started_by: "owner", started_at: now, pages_read: 0, cards_seen: 0, last_page_url: nil)
    end

    it "keeps the catalogue's address the adapter gives at that moment" do
      expect(described_class.start!(supplier, by: "owner").start_url).to eq(fnc_catalog_url(1)).and eq(supplier.adapter_instance.catalog_start_url)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "needs to be told who" do
      expect { described_class.start!(supplier, by: " ") }.to raise_error(CatalogWalk::Refused, /BY/)
      expect(described_class.count).to eq(0)
    end

    it "refuses a second walk while one is open or blocked, also where the database alone stands in the way" do
      open = described_class.start!(supplier, by: "owner")
      expect { described_class.start!(supplier, by: "owner") }.to raise_error(CatalogWalk::Refused, /unfinished already \(open\)/)

      open.block!("Http::BlockedError")
      expect { described_class.start!(supplier, by: "owner") }.to raise_error(CatalogWalk::Refused, /unfinished already \(blocked\)/)
      expect { described_class.new(supplier: supplier, status: "open", started_by: "x", started_at: now, start_url: fnc_catalog_url(1)).save!(validate: false) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "opens another once the one before is stopped or complete, and one per supplier" do
      described_class.start!(supplier, by: "owner").stop!(by: "owner")
      create(:catalog_walk, :complete, supplier: supplier)

      expect(described_class.start!(supplier, by: "owner")).to be_open
      expect(described_class.start!(create(:supplier), by: "owner")).to be_open
    end

    it "refuses a supplier that is not active" do
      supplier.update!(active: false)

      expect { described_class.start!(supplier, by: "owner") }.to raise_error(CatalogWalk::Refused, /not an active supplier/)
    end
  end

  describe "#stop!" do
    it "ends an open and a blocked walk for good" do
      open = create(:catalog_walk, supplier: supplier)
      blocked = create(:catalog_walk, :blocked)

      expect(open.stop!(by: "owner")).to have_attributes(status: "stopped", stopped_by: "owner", stopped_at: now)
      expect(blocked.stop!(by: "owner")).to be_stopped
      expect { open.resume!(by: "owner") }.to raise_error(CatalogWalk::Refused, /only a blocked walk/)
    end

    it "refuses a walk that is complete or stopped, and one nobody stands for" do
      expect { create(:catalog_walk, :complete).stop!(by: "owner") }.to raise_error(CatalogWalk::Refused, /nothing to stop/)
      expect { create(:catalog_walk, :stopped).stop!(by: "owner") }.to raise_error(CatalogWalk::Refused, /nothing to stop/)
      expect { create(:catalog_walk, supplier: supplier).stop!(by: nil) }.to raise_error(CatalogWalk::Refused, /BY/)
    end
  end

  describe "#resume!" do
    it "opens a blocked walk again where it stood, and starts its count of errors anew" do
      walk = create(:catalog_walk, :blocked, supplier: supplier, pages_read: 7, cards_seen: 140, last_page_url: "https://example.com/p7", errors_in_a_row: 3)

      expect(walk.resume!(by: "owner")).to have_attributes(
        status: "open", resumed_by: "owner", resumed_at: now, errors_in_a_row: 0, pages_read: 7, cards_seen: 140, last_page_url: "https://example.com/p7"
      )
    end

    it "refuses every walk that is not blocked, and one nobody stands for" do
      %i[complete stopped].each do |state|
        expect { create(:catalog_walk, state).resume!(by: "owner") }.to raise_error(CatalogWalk::Refused, /only a blocked walk/)
      end
      expect { create(:catalog_walk, supplier: supplier).resume!(by: "owner") }.to raise_error(CatalogWalk::Refused, /only a blocked walk/)
      expect { create(:catalog_walk, :blocked).resume!(by: "") }.to raise_error(CatalogWalk::Refused, /BY/)
    end

    it "refuses the walk of a supplier that is not active: nothing would read it on" do
      walk = create(:catalog_walk, :blocked, supplier: supplier)
      supplier.update!(active: false)

      expect { walk.resume!(by: "owner") }.to raise_error(CatalogWalk::Refused, /not an active supplier/)
      expect(walk.reload).to be_blocked
      expect(walk.stop!(by: "owner")).to be_stopped
    end
  end

  describe "#block! and #wait!" do
    it "blocks an open walk with the error's class, and no other" do
      open = create(:catalog_walk, supplier: supplier)
      complete = create(:catalog_walk, :complete)
      stopped = create(:catalog_walk, :stopped)

      expect(open.block!("Http::BlockedError")).to have_attributes(status: "blocked", blocked_at: now, last_error: "Http::BlockedError")
      expect(complete.block!("Http::BlockedError")).to be_complete
      expect(stopped.block!("Http::BlockedError")).to be_stopped
    end

    it "lets an open walk wait until the next business day begins, in the shop's time zone" do
      walk = create(:catalog_walk, supplier: supplier)

      # 10:00 UTC is 11:00 in Berlin on 23 December.
      expect(walk.wait!("Http::RateLimitedError")).to have_attributes(status: "open", waits_until: Time.utc(2026, 12, 23, 23), last_error: "Http::RateLimitedError")
      expect(walk.waiting?(Time.utc(2026, 12, 23, 22, 59))).to be(true)
      expect(walk.waiting?(Time.utc(2026, 12, 23, 23))).to be(false)

      # 23:30 UTC is already the 24th in Berlin.
      travel_to(Time.utc(2026, 12, 23, 23, 30))
      expect(walk.wait!("Http::RateLimitedError").waits_until).to eq(Time.utc(2026, 12, 24, 23))
    end
  end

  it "is never deleted" do
    walk = create(:catalog_walk, supplier: supplier)

    expect { walk.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(described_class.exists?(walk.id)).to be(true)
  end

  describe ".absence_basis" do
    def complete(ago, supplier: self.supplier) = create(:catalog_walk, :complete, supplier: supplier, started_at: ago.ago - 5.hours, completed_at: ago.ago)

    it "is nothing without two complete walks" do
      expect(described_class.absence_basis(supplier)).to be_nil

      complete(2.days)
      expect(described_class.absence_basis(supplier)).to be_nil
    end

    it "is the older of the two latest complete walks" do
      complete(20.days)
      older = complete(9.days)
      complete(2.days)

      expect(described_class.absence_basis(supplier)).to eq(older)
    end

    it "is nothing where one of the two is older than 30 days" do
      complete(31.days)
      complete(2.days)

      expect(described_class.absence_basis(supplier)).to be_nil
      expect(described_class.absence_basis(supplier, now: now - 1.day - 1.hour)).not_to be_nil
    end

    it "takes no walk that is open, blocked or stopped, and none of another supplier" do
      complete(2.days)
      create(:catalog_walk, :stopped, supplier: supplier)
      create(:catalog_walk, :blocked, supplier: supplier)
      complete(1.day, supplier: create(:supplier))

      expect(described_class.absence_basis(supplier)).to be_nil
    end

    it "takes only walks that were told how many listings there are and kept every card, and passes over the others" do
      older = complete(9.days)
      untold = complete(5.days)
      untold.update!(stated_total: nil)
      complete(2.days)
      expect(untold).not_to be_bears_absence
      expect(described_class.absence_basis(supplier)).to eq(older)

      lossy = complete(1.day)
      lossy.update!(cards_not_kept: 1)
      expect(lossy).not_to be_bears_absence
      expect(described_class.absence_basis(supplier)).to eq(older)

      older.update!(cards_not_kept: 2)
      expect(described_class.absence_basis(supplier)).to be_nil
    end

    it "takes only walks that began at the same address as the latest" do
      elsewhere = complete(9.days)
      elsewhere.update!(start_url: "#{supplier.base_url}/pre-order/?sort=newest")
      complete(2.days)
      expect(described_class.absence_basis(supplier)).to be_nil

      same = complete(6.days)
      expect(described_class.absence_basis(supplier)).to eq(same)
    end
  end

  describe "#cards_needed" do
    it "is 95 of 100 listings the catalogue said it has, rounded up, and nothing where no page said so" do
      walk = build(:catalog_walk, supplier: supplier)

      expect(walk.cards_needed).to be_nil
      { 1 => 1, 3 => 3, 20 => 19, 40 => 38, 41 => 39, 2000 => 1900, 5767 => 5479 }.each do |told, needed|
        walk.stated_total = told
        expect(walk.cards_needed).to eq(needed)
      end
    end
  end

  it "last moved when it last read a page, or when it started" do
    walk = build(:catalog_walk, supplier: supplier, started_at: now - 3.hours)

    expect(walk.moved_at).to eq(now - 3.hours)
    walk.last_read_at = now - 1.hour
    expect(walk.moved_at).to eq(now - 1.hour)
  end
end
