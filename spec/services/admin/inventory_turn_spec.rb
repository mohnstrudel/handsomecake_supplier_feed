require "rails_helper"

# The comparison of the older products, worked out one at a time in a
# process (#165): who waits is given the same one only where nothing it was
# read from changed. Titles and studios are made up.
RSpec.describe Admin::InventoryTurn do
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:supplier) { create(:fnc_supplier) }

  around { |example| travel_to(now) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }

  before do
    walk = catalogue_walks(supplier).last
    @card = catalogue_card("【PRE-ORDER】Nimbus Studio Harbour Mira", id: 101, walk: walk, thumbnail_url: card_picture_url(101))
    store_inventory([ inventory_row(1, title: "Made-up Saga - Mira | by Nimbus Studio", vendor: "Nimbus Studio") ], at: 7.days.ago)
  end

  def comparison(**options) = Admin::InventoryList.new({}, **options).comparison

  it "gives the same comparison to whoever asks while it is in use and nothing changed, for some seconds" do
    first = comparison
    expect(comparison).to equal(first)
    travel(described_class::SHARED_FOR + 1.second)
    expect(comparison).not_to equal(first)
  end

  it "keeps no comparison alive" do
    expect(described_class.instance_variable_get(:@last)&.comparison).to be_nil.or be_a(WeakRef)
    comparison
    expect(described_class.instance_variable_get(:@last).comparison).to be_a(WeakRef)
  end

  it "works it out anew after any change of what it was read from, within the same second" do
    old, fresh = taken_in_with_preorder(supplier: supplier, name: "Orrin", number: 9), returned_in_stock(supplier: supplier, name: "Orrin")
    row = SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product)
    changes = {
      "a join (#170)" => -> { row.update_columns(status: "joined", carried_by: "person", decided_by: "owner@example.com", decided_at: now) },
      "a card's title" => -> { @card.update_columns(title: "【PRE-ORDER】Nimbus Studio Mira") },
      "a picture of a listing" => -> { card_picture(@card, seed: 7) },
      "a picture of the shop" => -> { shop_picture(1, 1, seed: 7) },
      "an answer of a model" => -> { model_said(older_product(1, "Made-up Saga - Mira | by Nimbus Studio"), @card, "no") },
      "a word of a person" => -> { VendorDecision.create!(vendor: "Nimbus Studio", word: "not_suppliers", decided_by: "anna@example.com") },
      "that word is gone" => -> { VendorDecision.last.delete },
      "a product's title" => -> { ShopInventoryItem.update_all(product_title: "Made-up Saga - Tavi | by Nimbus Studio") }
    }
    changes.each do |what, change|
      before = comparison
      change.call
      expect(comparison).not_to equal(before), what
    end
    expect(comparison.verdicts.values.map(&:reason)).to eq(%w[picture_found])
  end

  it "asks for the version of every table a comparison is read from" do
    shop_picture(1, 1, seed: 7)
    card_picture(@card, seed: 7)
    asked = Set.new
    listen = ->(*, payload) { asked.merge(payload[:sql].scan(/(?:FROM|JOIN) "?(\w+)"?/i).flatten) unless payload[:name].to_s.match?(/SCHEMA|stamp/) }
    # Which reading it is of is said by its ID.
    list = Admin::InventoryList.new({})
    ActiveSupport::Notifications.subscribed(listen, "sql.active_record") do
      found = list.comparison
      found.verdicts.each_value { |verdict| [ verdict.candidates, verdict.shown_cards.map { |card| verdict.owner(card) }, verdict.nothing_listed_ended ] }
      found.counts
      found.unreadable
    end
    tables = asked & ApplicationRecord.connection.tables
    expect(tables).to include("shop_pictures", "card_pictures", "catalog_cards", "shop_inventory_items", "vendor_decisions")
    expect(tables - described_class::TABLES).to be_empty
  end

  it "reads what is there now, also where the request asked the same before" do
    ApplicationRecord.cache do
      expect(comparison.verdicts.values.map(&:reason)).to eq(%w[near_cards])
      # As another process does it: the request's query cache does not hear of it.
      ApplicationRecord.connection.raw_connection.exec("UPDATE catalog_cards SET title = '【PRE-ORDER】Nimbus Studio Mira'")
      expect(comparison.verdicts.values.map(&:reason)).to eq(%w[one_card])
    end
  end

  it "lets one work at a time: another waits, no longer than it may, and is told" do
    working, done = Queue.new, Queue.new
    other = Thread.new { described_class.fetch(0) { working << true && done.pop && instance_double(OlderProducts::Classes, verdicts: {}) } }
    working.pop
    expect { comparison(wait: 0.05) }.to raise_error(described_class::Busy)
    waiting = Thread.new { described_class.fetch(0, wait: 5) { raise "worked out twice at once" if other.alive? && done.num_waiting.positive?; instance_double(OlderProducts::Classes, verdicts: {}) } }
    done << true
    expect([ other.value, waiting.value ]).to all(be_present)
  ensure
    done << true
    other&.join
  end

  it "gives its turn back where working it out fails" do
    expect { described_class.fetch(0) { raise ArgumentError } }.to raise_error(ArgumentError)
    expect(comparison.counts.values.sum).to eq(1)
  end

  it "lets a page wait for less than the router does, and a job for longer" do
    expect(described_class::WAIT).to be < 30.seconds
    expect(described_class::WAIT_OF_JOB).to be > described_class::WAIT
  end
end
