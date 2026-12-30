require "rails_helper"

# One creation of a franchise's entry at a time (#115). A second database
# session plays the part of another worker that is creating one.
RSpec.describe Franchises::Lock do
  include ShopifyHelpers

  def key = "#{described_class::NAMESPACE}, #{described_class::KEY}"
  # Without waiting: an example that left the lock behind makes the next one fail, not hang.
  def hold_lock(connection) = expect(connection.exec("SELECT pg_try_advisory_lock(#{key})").getvalue(0, 0)).to eq("t")
  def give_back(connection) = connection.exec("SELECT pg_advisory_unlock(#{key})")
  def free?(connection) = connection.exec("SELECT pg_try_advisory_lock(#{key})").getvalue(0, 0) == "t" && give_back(connection).getvalue(0, 0) == "t"
  def no_wait = { wait: 0, sleeper: ->(_seconds) { raise "slept" } }

  it "grants the lock when nobody holds it and gives it back afterwards: another session gets it at once" do
    expect(described_class.with_entries(**no_wait) { |acquired| acquired }).to be(true)

    other_session { |connection| expect(free?(connection)).to be(true) }
    expect(described_class.with_entries(**no_wait) { |acquired| acquired }).to be(true)
  end

  it "does not grant the lock while another session holds it, and grants it once that session gave it back" do
    other_session do |connection|
      hold_lock(connection)
      expect(described_class.with_entries(**no_wait) { |acquired| acquired }).to be(false)

      # Given back by the session itself: a closed connection gives it back too, but not before the server noticed.
      give_back(connection)
      expect(described_class.with_entries(**no_wait) { |acquired| acquired }).to be(true)
    end
  end

  it "gives the lock back when the block raises" do
    expect { described_class.with_entries(**no_wait) { raise "boom" } }.to raise_error("boom")

    other_session { |connection| expect(free?(connection)).to be(true) }
  end

  # Review of #115: two confirmations seconds apart are both created. The
  # second waits for the first instead of ending as "not created".
  it "waits for a creation under way, and is granted the lock once that one gave it back" do
    other_session do |connection|
      hold_lock(connection)
      pauses = []
      sleeper = lambda do |seconds|
        pauses << seconds
        give_back(connection) if pauses.size == 2
      end

      expect(described_class.with_entries(sleeper: sleeper) { |acquired| acquired }).to be(true)
      expect(pauses).to eq([ 0.5, 0.5 ])
    end
  end

  # A confirmation runs in a job, with Rails' query cache on (#178).
  it "sees that the lock was given back also with the query cache on" do
    other_session do |connection|
      hold_lock(connection)
      times = [ 0, 1, 45 ]
      granted = ActiveRecord::Base.cache do
        described_class.with_entries(sleeper: ->(_seconds) { give_back(connection) }, clock: -> { times.shift }) { |acquired| acquired }
      end

      expect(granted).to be(true)
      expect(free?(connection)).to be(true)
    end
  end

  it "gives up after its time, and not before: 45 seconds" do
    other_session do |connection|
      hold_lock(connection)
      times = [ 0, 0.5, 44.9, 45 ]
      pauses = []

      granted = described_class.with_entries(sleeper: ->(seconds) { pauses << seconds }, clock: -> { times.shift || raise("asked for the time once more") }) { |acquired| acquired }

      expect(granted).to be(false)
      expect(pauses).to eq([ 0.5, 0.5 ])
      expect(described_class::WAIT).to eq(45.seconds)
    end
  end

  it "shares its number with no other lock of the application" do
    others = Dir[Rails.root.join("app/**/*.rb")].flat_map { |file| File.read(file).scan(/NAMESPACE = (\d[\d_]*)/).flatten }.map { |number| number.delete("_").to_i }

    expect(others.count(described_class::NAMESPACE)).to eq(1)
  end

  # What the lock is for: while another worker creates an entry, this one
  # reads nothing and sends nothing.
  it "keeps a second creation from reading or sending while one is under way" do
    shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed")
    stub_const("Franchises::Lock::WAIT", 0)

    other_session do |connection|
      hold_lock(connection)

      result = Franchises::ShopEntry.new(client: shopify_client(allow_mutations: true)).call(franchise)

      expect(result).to have_attributes(status: "blocked", detail: Franchises::ShopEntry::BUSY)
    end
    expect(shopify_requests).to be_empty
    expect(shop.mutations).to be_empty
    expect(franchise.reload.shopify_metaobject_id).to be_nil
  end
end
