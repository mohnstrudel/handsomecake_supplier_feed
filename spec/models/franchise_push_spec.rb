require "rails_helper"

# The ledger of the one write of the page "Franchises" (#115): a request is
# taken up once, ended once, and kept as it was recorded.
RSpec.describe FranchisePush do
  let(:franchise) { create(:franchise, name: "Sakamoto Days", status: "confirmed") }

  def request_entry(**values)
    described_class.create!({ franchise: franchise, franchise_name: franchise.name, requested_by: "anna@example.com", shop_domain: "test-shop.myshopify.com" }.merge(values))
  end

  def outcome(status = "created", **values) = Franchises::ShopEntry.result(status, "What came of it.", **values)

  # A statement the database refuses, in a savepoint of its own, so that the example goes on.
  def refused_by_database(constraint)
    expect { described_class.transaction(requires_new: true) { yield } }.to raise_error(ActiveRecord::StatementInvalid, /#{constraint}/)
  end

  it "is one open request per franchise, in the database" do
    request_entry

    expect { request_entry }.to raise_error(ActiveRecord::RecordNotUnique)
    other = create(:franchise, name: "Kaiju No. 8")
    expect { request_entry(franchise: other, franchise_name: other.name) }.not_to raise_error
  end

  it "allows the next request once the one before ended" do
    request_entry.finish!(outcome("failed"))

    expect { request_entry }.not_to raise_error
    expect(described_class.unfinished.count).to eq(1)
  end

  it "needs who asked, the franchise's name and the shop" do
    push = described_class.new

    expect(push).not_to be_valid
    expect(push.errors.attribute_names).to include(:franchise_name, :requested_by, :shop_domain)
  end

  describe "#claim!" do
    it "is true once, also for two processes that read the same row" do
      push = request_entry
      twin = described_class.find(push.id)

      expect(push.claim!).to be(true)
      expect(twin.claim!).to be(false)
      expect(push.claim!).to be(false)
      expect(push.reload.started_at).to be_present
    end

    it "is false for a request that was ended before it was taken up" do
      push = request_entry
      described_class.where(id: push.id).update_all(created_at: 11.minutes.ago)
      described_class.close_stale!(franchise)

      expect(push.claim!).to be(false)
      expect(push.reload).to have_attributes(started_at: nil, status: "failed")
    end

    it "is false for a request that ended without having started, however young it is" do
      push = request_entry
      described_class.where(id: push.id).update_all(finished_at: Time.current, status: "failed", detail: "Ended.")

      expect(push.claim!).to be(false)
      expect(push.reload).to have_attributes(started_at: nil, status: "failed", detail: "Ended.")
    end
  end

  # Review of #115: what the page shows as "never taken up" is never taken up.
  describe "the time a request may be taken up in" do
    it "is ten minutes from the click, to the second the page calls it never taken up" do
      now = Time.current.change(usec: 0)
      inside = request_entry
      described_class.where(id: inside.id).update_all(created_at: now - 10.minutes + 1.second)
      expect(inside.reload.unclaimed?(now)).to be(false)
      expect(inside.claim!(now: now)).to be(true)

      outside = request_entry(franchise: create(:franchise, name: "Kaiju No. 8"), franchise_name: "Kaiju No. 8")
      described_class.where(id: outside.id).update_all(created_at: now - 10.minutes)
      expect(outside.reload.unclaimed?(now)).to be(true)
      expect(outside.claim!(now: now)).to be(false)
      expect(outside.reload).to have_attributes(started_at: nil, finished_at: nil)
    end

    it "ends a request that is past it with the page's sentence, once, and no other request" do
      old = request_entry
      described_class.where(id: old.id).update_all(created_at: 3.days.ago)

      expect(old.expire!).to be(true)
      expect(old).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP, started_at: nil, finished_at: be_present)
      expect { old.expire! }.not_to change { old.reload.finished_at }

      fresh = request_entry
      expect(fresh.expire!).to be(false)
      expect(fresh.reload.finished_at).to be_nil
      fresh.claim!
      described_class.where(id: fresh.id).update_all(created_at: 1.hour.ago)
      expect(fresh.expire!).to be(false)
      expect(fresh.reload).to have_attributes(status: nil, finished_at: nil)
    end
  end

  describe ".under_way?" do
    it "is true while a request waits or is being worked on, and for that franchise only" do
      other = create(:franchise, name: "Kaiju No. 8")
      expect(described_class.under_way?(franchise)).to be(false)

      push = request_entry
      expect(described_class.under_way?(franchise)).to be(true)
      expect(described_class.under_way?(other)).to be(false)

      push.claim!
      expect(described_class.under_way?(franchise)).to be(true)
      push.finish!(outcome("failed"))
      expect(described_class.under_way?(franchise)).to be(false)
    end

    it "is false for a request that was dropped or broke off: nothing is at work on it any more" do
      push = request_entry
      described_class.where(id: push.id).update_all(created_at: 11.minutes.ago)
      expect(described_class.under_way?(franchise)).to be(false)

      described_class.where(id: push.id).update_all(started_at: 11.minutes.ago)
      expect(described_class.under_way?(franchise)).to be(false)
    end
  end

  describe ".written" do
    it "is the attempts after which the shop may hold an entry the app created: created, and not known" do
      statuses = described_class::STATUSES.to_h do |status|
        push = request_entry
        push.finish!(outcome(status, id: ("gid://shopify/Metaobject/5" if %w[created linked].include?(status))))
        [ push.id, status ]
      end

      expect(described_class.written.pluck(:id).map { |id| statuses.fetch(id) }).to contain_exactly("created", "unknown")
    end
  end

  describe "#finish!" do
    it "writes the outcome once: what an attempt was ended with stays" do
      push = request_entry
      push.claim!
      steps = [ { "name" => "scopes", "status" => "ok" } ]

      expect(push.finish!(outcome("created", id: "gid://shopify/Metaobject/5", similar: [ { "id" => "gid://shopify/Metaobject/4", "name" => "Sakamoto" } ], steps: steps))).to be(true)
      expect(push.finish!(outcome("failed"))).to be(false)

      expect(push.reload).to have_attributes(
        status: "created", detail: "What came of it.", shopify_metaobject_id: "gid://shopify/Metaobject/5",
        similar_entries: [ { "id" => "gid://shopify/Metaobject/4", "name" => "Sakamoto" } ], steps: steps, finished_at: be_present
      )
      expect(push).to be_in_shop
    end

    it "accepts the statuses of the list only" do
      push = request_entry

      refused_by_database("franchise_pushes_status_known") { push.finish!(outcome("done")) }
      expect(push.reload).not_to be_finished
      expect(described_class.new(status: "done").tap(&:valid?).errors.attribute_names).to include(:status)
    end
  end

  it "is never changed or deleted once it ended" do
    push = request_entry
    push.finish!(outcome("refused"))

    expect(push).to be_readonly
    expect { push.update!(detail: "Other") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { push.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { push.delete }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { request_entry.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end

  it "outlives its franchise: a merge takes the franchise away, and the row keeps the name" do
    push = request_entry
    push.finish!(outcome("unknown"))
    Franchises::Directory.new.merge(franchise, into: create(:franchise, name: "Sakamoto"))

    expect(described_class.find(push.id)).to have_attributes(franchise_id: nil, franchise_name: "Sakamoto Days", status: "unknown")
  end

  describe ".close_stale!" do
    it "leaves a request alone that waits or is being worked on" do
      waiting = request_entry
      described_class.close_stale!(franchise)
      expect(waiting.reload).to have_attributes(finished_at: nil)
      expect(waiting).to be_pending

      waiting.claim!
      described_class.where(id: waiting.id).update_all(created_at: 30.minutes.ago, started_at: 9.minutes.ago)
      described_class.close_stale!(franchise)
      expect(waiting.reload.finished_at).to be_nil
    end

    it "ends a request that was never taken up as failed: nothing was sent" do
      push = request_entry
      described_class.where(id: push.id).update_all(created_at: 10.minutes.ago - 1.second)
      expect(push.reload).to be_unclaimed

      described_class.close_stale!(franchise)

      expect(push.reload).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP, started_at: nil)
    end

    it "ends a request that started and never finished as unknown: what it sent is not known" do
      push = request_entry
      described_class.where(id: push.id).update_all(created_at: 1.hour.ago, started_at: 10.minutes.ago - 1.second)
      expect(push.reload).to be_interrupted

      described_class.close_stale!(franchise)

      expect(push.reload).to have_attributes(status: "unknown", detail: FranchisePush::NEVER_FINISHED)
      expect(push).not_to be_in_shop
    end

    it "touches no other franchise's request and no finished one" do
      other = create(:franchise, name: "Kaiju No. 8")
      theirs = request_entry(franchise: other, franchise_name: other.name)
      described_class.where(id: theirs.id).update_all(created_at: 1.hour.ago)
      done = request_entry
      done.finish!(outcome("created", id: "gid://shopify/Metaobject/5"))

      described_class.close_stale!(franchise)

      expect(theirs.reload.finished_at).to be_nil
      expect(done.reload.status).to eq("created")
    end
  end

  it "names the latest attempt of each franchise" do
    other = create(:franchise, name: "Kaiju No. 8")
    request_entry.finish!(outcome("failed"))
    latest = request_entry
    theirs = request_entry(franchise: other, franchise_name: other.name)

    expect(described_class.latest_by_franchise([ franchise.id, other.id, -1 ])).to eq(franchise.id => latest, other.id => theirs)
    expect(described_class.latest_by_franchise([])).to eq({})
  end

  describe "the database's own checks" do
    it "refuses a status without an end and an end without a status" do
      push = request_entry

      refused_by_database("franchise_pushes_status_when_finished") { described_class.where(id: push.id).update_all(status: "failed") }
      refused_by_database("franchise_pushes_status_when_finished") { described_class.where(id: push.id).update_all(finished_at: Time.current) }
    end

    it "refuses \"created\" or \"linked\" without the entry they name" do
      %w[created linked].each do |status|
        push = request_entry(franchise: create(:franchise), franchise_name: "Another")

        refused_by_database("franchise_pushes_entry_named") { push.finish!(outcome(status)) }
        expect(push.reload).not_to be_finished
      end
    end

    it "refuses lists that are no lists" do
      refused_by_database("franchise_pushes_record_shapes") { request_entry(shown_ids: { "a" => 1 }) }
      push = request_entry
      refused_by_database("franchise_pushes_record_shapes") { described_class.where(id: push.id).update_all(steps: {}) }
    end
  end
end
