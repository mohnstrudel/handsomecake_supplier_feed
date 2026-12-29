require "rails_helper"

# The hour's portion of the cards' pictures (#165): each address once, as the
# last thing of the hourly entry, for five minutes and never past minute 25,
# and nothing after a refusal.
RSpec.describe Synchronization::CardPictures do
  let(:supplier) { create(:fnc_supplier) }
  let(:started) { Time.utc(2026, 12, 28, 10, 5) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:run) { create(:sync_run, supplier: supplier, status: "succeeded") }

  around { |example| travel_to(started) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }
  before { stub_fnc_robots }

  def card(id, seen: started - id.minutes, title: "【PRE-ORDER】Nimbus Studio #{id}", **more) = catalogue_card(title, id: id, walk: walk, thumbnail_url: card_picture_url(id), last_seen_at: seen, **more)
  def portion(**options) = described_class.after_sync(supplier, run, **options)
  def asked = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.to_s[%r{images/(\w+)\.}, 1] }.compact
  def row(id) = CardPicture.find_by!(external_id: id.to_s)

  it "reads each card's picture once, the one seen last first, keeps its fingerprint and asks for nothing the next hour" do
    [ 1, 2 ].each { |id| card(id) && stub_picture(card_picture_url(id), seed: id) }

    expect(portion).to have_attributes(outcome: :read, read: 2, failed: 0, left: 0)
    expect(asked).to eq(%w[1 2])
    expect(row(1)).to have_attributes(url: card_picture_url(1), byte_size: picture_file(1).bytesize, sha256: Digest::SHA256.hexdigest(picture_file(1)), attempts: 1, failure: nil, read_at: started)
    expect(Images::Fingerprint.parse(row(1).fingerprint)).to be_informative
    expect(portion).to be_nil
    expect(SyncRun.count).to eq(1)
  end

  it "reads the picture of a listing without a card, and asks for none of an address that is missing or too long, of a card with a listing twice, or of a listing that is gone" do
    card(1)
    create(:product, supplier: supplier, external_id: "1", thumbnail_url: card_picture_url("other"))
    create(:product, supplier: supplier, external_id: "2", thumbnail_url: card_picture_url(2))
    create(:product, supplier: supplier, external_id: "3", thumbnail_url: card_picture_url(3), delisted_at: 1.day.ago)
    catalogue_card("x", id: 4, walk: walk, thumbnail_url: nil)
    catalogue_card("x", id: 5, walk: walk, thumbnail_url: card_picture_url("a" * 2_000))

    expect(CardPicture.due(supplier).sort).to eq([ [ "1", card_picture_url(1) ], [ "2", card_picture_url(2) ] ])
    expect(CardPicture.figures(supplier)).to have_attributes(cards: 2, read: 0, failed: {}, latest: nil)
  end

  it "reads a card's new picture and keeps the fingerprint of the one before" do
    one = card(1)
    stub_picture(card_picture_url(1), seed: 1)
    portion
    one.update!(thumbnail_url: card_picture_url("1b"))
    stub_picture(card_picture_url("1b"), seed: 2)

    expect(portion).to have_attributes(read: 1)
    expect(CardPicture.order(:id).pluck(:url)).to eq([ card_picture_url(1), card_picture_url("1b") ])
    expect(CardPicture.figures(supplier)).to have_attributes(cards: 1, read: 1)
  end

  it "asks again a day later, three times in all, for what did not answer, and never for what is gone or no picture" do
    [ 1, 2, 3, 4, 5 ].each { |id| card(id) }
    stub_page(card_picture_url(5))
    stub_request(:get, card_picture_url(1)).to_return(status: 500)
    stub_request(:get, card_picture_url(2)).to_return(status: 404)
    stub_picture(card_picture_url(3), body: "nothing")
    stub_request(:get, card_picture_url(4)).to_timeout

    expect(portion).to have_attributes(outcome: :read, read: 0, failed: 5, left: 0)
    expect(CardPicture.figures(supplier).failed).to eq("Http::StatusError" => 1, "Http::NotFoundError" => 1, "Images::UnsupportedFormatError" => 1, "Http::RequestFailedError" => 1, "Images::PageInsteadError" => 1)
    due = ->(after) { CardPicture.due(supplier, now: started + after).map(&:first) }
    expect(due.call(23.hours)).to eq([])
    expect(due.call(25.hours)).to eq(%w[1 4 5])
    row(1).update!(attempts: 3)
    expect(due.call(25.hours)).to eq(%w[4 5])

    travel(25.hours)
    stub_picture(card_picture_url(4), seed: 4)
    described_class.after_sync(supplier, run)
    expect(row(4)).to have_attributes(attempts: 2, failure: nil, fingerprint: be_present)
  end

  it "reads a fingerprint of an earlier version again" do
    one = card(1)
    card_picture(one, seed: 1).update!(fingerprint: print_of(1).to_s.sub(/\A1:/, "0:"))
    stub_picture(card_picture_url(1), seed: 1)
    expect(portion).to have_attributes(read: 1)
    expect(row(1)).to have_attributes(attempts: 1, fingerprint: a_string_starting_with("1:"))
  end

  it "takes five minutes at most, ends at minute 25 whenever it starts, and begins nothing in the last seconds" do
    40.times { |id| card(id + 1) }
    now = nil
    allow_any_instance_of(Images::SmallFile).to receive(:read) { (now += 30) && Images::SmallFile::Result.new(fingerprint: print_of(1).to_s, sha256: "a", byte_size: 1) }
    { 0 => 10, 19 => 10, 23 => 4 }.each do |minute, pictures|
      CardPicture.delete_all
      now = started.change(min: minute)
      expect(portion(clock: -> { now })).to have_attributes(outcome: :read, read: pictures, left: 40 - pictures), minute.to_s
    end
    [ started.change(min: 24, sec: 45), started.change(min: 25), started.change(min: 55) ].each do |time|
      CardPicture.delete_all
      expect(portion(clock: -> { time })).to have_attributes(outcome: :too_late, read: 0, left: 40)
    end
  end

  it "reads one picture at a time at the image host's interval, under the supplier's lock" do
    card(1)
    stub_picture(card_picture_url(1))
    expect(Synchronization::Lock).to receive(:with_supplier_lock).with(supplier).and_yield(false)
    expect(portion).to have_attributes(outcome: :locked, left: 1)
    expect(asked).to be_empty
  end

  it "ends at a refusal, which is reported as a run and holds the supplier back until a synchronisation went through, and the pictures for a day" do
    [ 1, 2 ].each { |id| card(id) }
    stub_request(:get, card_picture_url(1)).to_return(status: 403)

    expect(portion).to have_attributes(outcome: :refused, read: 0, failed: 1, left: 1)
    expect(asked).to eq(%w[1])
    expect(SyncRun.recent.first).to have_attributes(mode: "refresh", trigger: "card_pictures", status: "blocked", requests_count: 1, refusal: a_hash_including("type" => "Http::BlockedError", "status" => 403))

    expect(described_class.refused_until(supplier)).to eq(started + 1.day)
    # A day later the supplier's last word decides, as for everything of it.
    travel(1.day)
    stub_picture(card_picture_url(2), seed: 2)
    expect(portion).to have_attributes(outcome: :held_back, left: 1)
    create(:sync_run, supplier: supplier, status: "succeeded", started_at: Time.current)
    expect(portion).to have_attributes(outcome: :read, read: 1)
    # The picture that was refused is not asked for again.
    travel(3.days)
    expect(CardPicture.due(supplier)).to eq([])
  end

  it "asks an image host that goes on refusing once a day, so that the listings for the stock are held back until the next good synchronisation and no longer" do
    (1..5).each { |id| card(id) && stub_request(:get, card_picture_url(id)).to_return(status: 403) }
    # Each hour: the synchronisation goes through, a portion may follow, and at :30 the stock may ask for listings.
    free = (0..30).map do |hour|
      travel_to(started + hour.hours)
      synced = create(:sync_run, supplier: supplier, status: "succeeded", started_at: Time.current - 2.minutes)
      described_class.after_sync(supplier, synced)
      travel_to(Time.current.change(min: 30))
      Shopify::ListingReading.held_back(supplier).nil?
    end

    expect(free.each_index.reject { |hour| free[hour] }).to eq([ 0, 24 ])
    expect(asked).to eq(%w[1 2])
    expect(SyncRun.where(trigger: "card_pictures").count).to eq(2)
  end

  it "ends at a 429 too" do
    card(1)
    stub_request(:get, card_picture_url(1)).to_return(status: 429)
    expect(portion).to have_attributes(outcome: :refused)
    expect(SyncRun.recent.first).to have_attributes(status: "partial", refusal: a_hash_including("type" => "Http::RateLimitedError"))
  end

  it "asks for no picture after a synchronisation or a slice of the walk that was refused" do
    card(1)
    blocked = create(:sync_run, supplier: supplier, status: "blocked")
    walked = Synchronization::CatalogueWalk::Result
    expect(described_class.after_sync(supplier, blocked)).to have_attributes(outcome: :held_back)
    %i[blocked rate_limited].each { |outcome| expect(portion(walk: instance_double(walked, outcome: outcome))).to have_attributes(outcome: :held_back) }
    expect(asked).to be_empty
  end

  it "ends where the image host does not answer again and again" do
    7.times { |id| card(id + 1) && stub_request(:get, card_picture_url(id + 1)).to_timeout }
    expect(portion).to have_attributes(outcome: :unanswered, failed: 5, left: 2)
  end

  it "ends where web pages come in place of the pictures again and again" do
    7.times { |id| card(id + 1) && stub_page(card_picture_url(id + 1)) }
    expect(portion).to have_attributes(outcome: :unanswered, failed: 5, left: 2)
  end

  it "marks no picture as failed where libvips cannot be used" do
    card(1)
    allow(Images::Processor).to receive(:problem).and_return("libvips is missing")
    expect(portion).to have_attributes(outcome: :no_library, left: 1)
    expect(CardPicture.count).to eq(0)
  end

  it "is not stopped by a picture that ended the process: that one is asked for again a day later" do
    card(1)
    allow_any_instance_of(Images::SmallFile).to receive(:read).and_raise(PictureHelpers::Killed)
    expect { portion }.to raise_error(PictureHelpers::Killed)
    expect(row(1)).to have_attributes(failure: "Interrupted", attempts: 1)
    expect(portion).to be_nil
  end

  it "reads the pictures beside products that are not clear first, those with units on offer before the others, where more are due than a portion takes" do
    stub_const("#{described_class}::MOST", 3)
    card(1, seen: started, title: "【PRE-ORDER】Other Works Vale")
    card(2, title: "【IN-STOCK】Nimbus Studio Tavi 2.0")
    card(3, title: "【PRE-ORDER】Nimbus Studio Orrin Deluxe")
    card(4, seen: started - 5.minutes, title: "【PRE-ORDER】Other Works Mira")
    [ 1, 2, 3, 4 ].each { |id| stub_picture(card_picture_url(id), seed: id) }
    store_inventory([ inventory_row(2, title: "Made-up Saga - Tavi | by Nimbus Studio", vendor: "Nimbus Studio", level: [ 0, 0, 0 ]), inventory_row(3, title: "Made-up Saga - Orrin | by Nimbus Studio", vendor: "Nimbus Studio", level: [ 4, 4, 0 ]) ], at: 7.days.ago)
    expect(Admin::InventoryList.new({}).cards_in_question).to eq(%w[3 2])

    expect(portion).to have_attributes(read: 3, left: 1)
    expect(asked).to eq(%w[3 2 1])
  end
end
