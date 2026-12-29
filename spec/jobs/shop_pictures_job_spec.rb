require "rails_helper"

# The button "Read the shop's pictures" (#165): slices that hand on to each
# other, one at a time, that survive a restart, stop at a refusal, and write
# the pictures' table and their own reading alone.
RSpec.describe ShopPicturesJob do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 28, 10) }
  let(:reading) { ShopPictureReading.request!(by: "owner@example.com") }
  let(:rows) { [ 1, 2, 3 ].map { |id| inventory_row(id, title: "Made-up Saga - #{%w[Mira Tavi Orrin][id - 1]} | by Nimbus Studio", vendor: "Nimbus Studio", level: [ id == 3 ? 5 : 0, 5, 0 ]) } }

  around { |example| travel_to(now) { with_env(PictureHelpers::SHOP_ENV) { example.run } } }

  before do
    supplier
    store_inventory(rows)
    stub_shop("ShopPictures" => shop_pictures_answer(1 => [ media(11), media(12) ], 2 => [ media(21) ], 3 => [ media(31) ]))
    [ 11, 12, 21, 31 ].each { |id| stub_picture(shop_picture_url(id), seed: id) }
  end

  def slice(number = 0) = described_class.perform_now(reading.id, number)
  def queued = enqueued_jobs.map { |job| [ job["arguments"].last, job[:at] && (Time.zone.at(job[:at]) - now).round ] }
  def asked = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.to_s[%r{made-up/(\d+)}, 1] }.compact
  def picture(id) = ShopPicture.find_by!(media_id: "gid://shopify/MediaImage/#{id}")
  # The clock moves on by this much with every picture.
  def each_takes(seconds)
    allow_any_instance_of(Images::SmallFile).to receive(:read).and_wrap_original { |original, *arguments| original.call(*arguments).tap { travel(seconds) } }
  end

  it "reads the addresses of the compared products by queries and each small picture once, those with units on offer first" do
    slice

    expect(shopify_operations).to eq(%w[ShopPictures])
    expect(shopify_requests.map { |body| Shopify::Document.read_only?(body["query"]) }).to all(be(true))
    expect(asked).to eq(%w[31 11 12 21])
    expect(reading.reload).to have_attributes(state: "complete", products_count: 3, pictures_count: 4, slices: 1, failure: nil)
    expect(ShopPicture.where(fingerprint: nil)).to be_empty
    expect(picture(11).fingerprint).not_to eq(picture(12).fingerprint)
  end

  # #170: a successor listing is recognised by them, long after the take-over.
  it "reads those of a product taken in for its stock too, also once its stock was taken over and it is compared no more, after the others" do
    old = taken_in_with_preorder(supplier: supplier, name: "Mira", number: 1, pictures: [])
    old.shop_product.shop_variants.sole.update!(managed_since: 1.day.ago, managed_by: "owner@example.com", purchases_count_from: Date.current, location_id: "gid://shopify/Location/11")
    expect(Admin::InventoryList.new({}).compared_in_order).to eq(%w[3 2].map { |id| "gid://shopify/Product/#{id}" })
    slice

    expect(asked).to eq(%w[31 21 11 12])
    old.update_columns(hold: nil)
    stub_shop("ShopPictures" => shop_pictures_answer(2 => [ media(21) ], 3 => [ media(31) ]))
    described_class.perform_now(ShopPictureReading.request!(by: "owner@example.com").id, 0)
    expect(ShopPicture.distinct.pluck(:shopify_product_id)).to contain_exactly("gid://shopify/Product/2", "gid://shopify/Product/3")
  end

  it "asks with a client built to read" do
    expect(Shopify::Pictures).to receive(:new).and_wrap_original { |original, client:| expect(client).to(be_read_only) && original.call(client: client) }
    slice
  end

  it "writes the pictures and its own reading, and nothing else" do
    reading
    everything = -> { ApplicationRecord.connection.tables.without("shop_pictures", "shop_picture_readings", "http_throttles").sort.to_h { |table| [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{table} ORDER BY 1").to_a ] } }
    before = everything.call
    slice
    expect(reading.reload).to be_complete
    expect(everything.call).to eq(before)
  end

  it "ends its slice after some minutes and hands on to the next, behind every other job that waits" do
    each_takes(2.minutes)
    slice

    expect(asked).to eq(%w[31 11])
    expect(reading.reload).to have_attributes(state: "reading", slices: 1)
    # The one that would make up for a restart, and the next one at once.
    expect(queued).to eq([ [ 1, 300 ], [ 1, nil ] ])
    expect(enqueued_jobs.map { |job| job["priority"] }).to all(eq(50))
    expect(described_class.new.priority).to eq(50)

    slice(1)
    expect(asked).to eq(%w[31 11 12 21])
    expect(shopify_operations).to eq(%w[ShopPictures])
    # The one that was queued for a restart finds that its turn is over.
    expect { slice(1) }.not_to change { [ reading.reload.slices, enqueued_jobs.size ] }
    slice(2)
    expect(reading.reload).to be_complete
  end

  it "goes on after a restart in the middle, and does not take up again the picture that ended the process" do
    allow_any_instance_of(Images::SmallFile).to receive(:read).and_wrap_original { |original, url| url.include?("made-up/11") ? raise(PictureHelpers::Killed) : original.call(url) }
    expect { slice }.to raise_error(PictureHelpers::Killed)
    expect(queued).to eq([ [ 1, 300 ] ])
    expect(picture(11)).to have_attributes(failure: "Interrupted", fingerprint: nil)

    slice(1)
    expect(reading.reload).to be_complete
    expect(picture(12).fingerprint).to be_present
    expect(picture(11).failure).to eq("Interrupted")
  end

  it "never reads twice at once: a slice that finds another at work looks again a minute later" do
    allow(described_class::Lock).to receive(:hold).and_yield(false)
    slice
    expect(queued).to eq([ [ 0, 60 ] ])
    expect(reading.reload.slices).to eq(0)
    expect(asked).to be_empty
  end

  it "holds one lock for every reading, in the database" do
    other = PG.connect(dbname: ShopPicture.connection.current_database, **ShopPicture.connection_db_config.configuration_hash.slice(:host, :port, :password), **{ user: ShopPicture.connection_db_config.configuration_hash[:username] }.compact)
    other.exec("SELECT pg_advisory_lock(#{described_class::Lock::NAMESPACE}, 1)")
    expect(described_class::Lock.hold { |held| held }).to be(false)
  ensure
    other&.close
  end

  it "stops at a refusal, keeps what was read, and the next reading goes on with that picture last" do
    stub_request(:get, shop_picture_url(11)).to_return(status: 403)
    slice

    expect(asked).to eq(%w[31 11])
    expect(reading.reload).to have_attributes(state: "failed", error_class: "Http::BlockedError", failure: a_string_including("HTTP 403", "Wait an hour, then start it again"))
    expect(queued).to eq([ [ 1, 300 ] ])
    expect { slice(1) }.not_to(change { enqueued_jobs.size })

    stub_picture(shop_picture_url(11), seed: 11)
    WebMock::RequestRegistry.instance.reset!
    again = ShopPictureReading.request!(by: "owner@example.com")
    described_class.perform_now(again.id)
    expect(asked).to eq(%w[12 21 11])
    expect(again.reload).to be_complete
  end

  it "stops where the picture server does not answer again and again, and not for single pictures that are gone or no pictures" do
    stub_const("#{described_class}::UNANSWERED_IN_A_ROW", 2)
    stub_request(:get, shop_picture_url(31)).to_timeout
    stub_request(:get, shop_picture_url(11)).to_return(status: 404)
    stub_picture(shop_picture_url(12), body: "%PDF", headers: { "Content-Type" => "application/pdf" })
    slice
    expect(reading.reload).to be_reading
    expect(ShopPicture.where.not(failure: nil).order(:media_id).pluck(:failure)).to eq(%w[Http::NotFoundError Images::NotAnImageError Http::RequestFailedError])
    reading.fail!("Closed.")

    [ 11, 12 ].each { |id| stub_request(:get, shop_picture_url(id)).to_return(status: 503) }
    again = ShopPictureReading.request!(by: "owner@example.com")
    described_class.perform_now(again.id)
    expect(again.reload).to have_attributes(state: "failed", failure: described_class::UNANSWERED)
  end

  describe "a picture that was not answered" do
    before { stub_request(:get, shop_picture_url(31)).to_timeout }

    it "is asked for again some minutes later, after all others, and read then" do
      slice
      expect(asked).to eq(%w[31 11 12 21])
      expect(queued).to eq([ [ 1, 300 ], [ 1, 240 ] ])
      expect(reading.reload).to be_reading

      # Too early: nothing is asked for, and the rest of the time is waited.
      travel(1.minute)
      WebMock::RequestRegistry.instance.reset!
      stub_picture(shop_picture_url(31), seed: 31)
      expect { slice(1) }.not_to(change { asked })
      expect(enqueued_jobs.last["arguments"].last).to eq(2)
      expect(Time.zone.at(enqueued_jobs.last[:at])).to eq(now + 4.minutes)

      travel(3.minutes)
      slice(2)
      expect(asked).to eq(%w[31])
      expect(reading.reload).to be_complete
      expect(picture(31)).to have_attributes(failure: nil, attempts: 2, fingerprint: be_present)
    end

    it "is asked for three times in one reading, which is complete then, and again by the next" do
      3.times do |number|
        slice(number)
        travel(4.minutes)
      end
      expect(reading.reload).to be_complete
      expect(picture(31)).to have_attributes(failure: "Http::RequestFailedError", attempts: 3)

      again = ShopPictureReading.request!(by: "owner@example.com")
      stub_picture(shop_picture_url(31), seed: 31)
      described_class.perform_now(again.id)
      expect(again.reload).to be_complete
      expect(picture(31)).to have_attributes(failure: nil, attempts: 1)
    end

    it "is left to the next reading where the server is silent again and again, and the reading is complete" do
      stub_const("#{described_class}::UNANSWERED_IN_A_ROW", 2)
      stub_request(:get, shop_picture_url(12)).to_timeout
      slice
      travel(4.minutes)
      WebMock::RequestRegistry.instance.reset!
      slice(1)
      expect(asked).to eq(%w[31 12])
      expect(reading.reload).to be_complete
      expect(ShopPicture.where(attempts: 2).pluck(:failure)).to eq(%w[Http::RequestFailedError] * 2)
    end

    it "is not asked for again where the CDN refuses then: the reading stops" do
      slice
      travel(4.minutes)
      stub_request(:get, shop_picture_url(31)).to_return(status: 429)
      slice(1)
      expect(reading.reload).to have_attributes(state: "failed", error_class: "Http::RateLimitedError")
    end
  end

  it "takes a web page in place of a picture for no answer: again and again, it stops the reading" do
    stub_const("#{described_class}::UNANSWERED_IN_A_ROW", 3)
    [ 31, 11, 12, 21 ].each { |id| stub_page(shop_picture_url(id)) }
    slice
    expect(asked).to eq(%w[31 11 12])
    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::UNANSWERED)
    expect(picture(31).failure).to eq("Images::PageInsteadError")
  end

  it "remembers which products had no picture in the shop, and not one that is gone or whose picture is still processed" do
    rows << inventory_row(4, title: "Made-up Saga - Vale | by Nimbus Studio", vendor: "Nimbus Studio", level: [ 0, 0, 0 ])
    store_inventory(rows, at: 1.minute.ago)
    stub_shop("ShopPictures" => shop_pictures_answer(1 => [ media(11), media(12, url: nil, status: "PROCESSING") ], 2 => [], 3 => [ media(31, url: nil, status: "PROCESSING") ]))
    slice
    expect(reading.reload).to have_attributes(state: "complete", products_count: 2, pictures_count: 1, without_pictures: [ "gid://shopify/Product/2" ])
    expect(ShopPictureReading.last_addressed).to eq(reading)
  end

  it "keeps no address of a reading that is not complete, and says why" do
    slice
    stub_shop("ShopPictures" => shopify_ok({ "nodes" => [] }))
    again = ShopPictureReading.request!(by: "owner@example.com")
    described_class.perform_now(again.id)
    expect(again.reload).to have_attributes(state: "failed", failure: a_string_starting_with("The addresses of the shop's pictures were not read completely"), pictures_count: nil)
    expect(ShopPicture.count).to eq(4)
  end

  it "gives up where reading the addresses was cut off again and again" do
    reading.update!(slices: 3)
    slice(3)
    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::ADDRESSES_BROKE)
    expect(shopify_operations).to be_empty
  end

  it "asks for nothing without a configured shop, for another shop, without libvips, or with nothing to compare" do
    expect_failure = lambda do |why, **options|
      row = ShopPictureReading.request!(by: "owner@example.com", **options)
      described_class.perform_now(row.id)
      expect(row.reload.failure).to eq(why)
      expect([ asked, shopify_operations ]).to eq([ [], [] ])
    end

    allow(FeedSettings).to receive(:shopify_configured?).and_return(false, true)
    expect_failure.call(described_class::NOT_CONFIGURED)
    expect_failure.call(described_class::OTHER_SHOP, domain: "other-shop.myshopify.com")
    allow(Images::Processor).to receive(:problem).and_return("libvips is missing", nil)
    expect_failure.call("The app cannot open pictures (libvips is missing), so nothing was read.")
    ShopInventoryItem.delete_all
    expect_failure.call(described_class::NOTHING_COMPARED)
  end

  it "closes the reading where the application itself breaks, and raises" do
    allow(ShopPicture).to receive(:due).and_raise(ArgumentError, "secret detail")
    expect { slice }.to raise_error(ArgumentError)
    expect(reading.reload).to have_attributes(state: "failed", failure: described_class::BROKE, error_class: "ArgumentError")
  end

  it "ends without a word where the reading was closed while it read" do
    allow_any_instance_of(Images::SmallFile).to receive(:read).and_wrap_original { |original, *arguments| original.call(*arguments).tap { reading.fail!("Closed.") } }
    stub_const("#{described_class}::BATCH", 1)
    slice
    expect(asked).to eq(%w[31])
    expect(reading.reload.failure).to eq("Closed.")
    expect(queued).to eq([ [ 1, 300 ] ])
  end
end
