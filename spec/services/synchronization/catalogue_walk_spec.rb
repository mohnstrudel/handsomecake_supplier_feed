require "rails_helper"

# The walk of the supplier's whole catalogue, cards only (#114, part 2). The
# supplier is WebMock; every answer moves the walk's clock on by four minutes
# (spec/support/catalogue_walk_helpers.rb), so that a slice of ten minutes
# reads three pages.
RSpec.describe Synchronization::CatalogueWalk do
  let!(:supplier) { create(:fnc_supplier) }
  # 10:01 UTC: a slice may read until 10:11.
  let(:t0) { Time.utc(2026, 12, 23, 10, 1) }
  let(:walk) { CatalogWalk.start!(supplier, by: "spec") }
  # Ten listings on five pages, newest first.
  let(:catalogue) { [ [ 110, 109 ], [ 108, 107 ], [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ] }

  around { |example| travel_to(t0) { example.run } }

  before { stub_fnc_robots }

  def slice!(on = walk) = described_class.new(supplier, on, clock: walk_clock).call
  def card_ids(of = walk) = CatalogCard.seen_by(of).order(:external_id).pluck(:external_id).map(&:to_i)
  def next_hour! = walk_clock_advance(3600 - (@walk_elapsed.to_i % 3600))

  # A stand-in run of the hour's synchronisation, as Runner leaves it.
  def sync_run(status: "succeeded", errors: [])
    create(:sync_run, supplier: supplier, status: status, started_at: t0, finished_at: t0, error_summary: errors)
  end

  describe "a walk to its end" do
    before { stub_walk_catalogue(catalogue) }

    it "reads the catalogue in slices along the page's own next links, and is complete only at a page without one" do
      first = slice!

      expect(first).to have_attributes(outcome: :read, pages: 3, cards: 6)
      expect(walk.reload).to have_attributes(
        status: "open", pages_read: 3, cards_seen: 6, lowest_id: 105, slices: 1, completed_at: nil,
        last_page_url: fnc_catalog_url(3), previous_page_url: fnc_catalog_url(2)
      )
      expect(walk_requests(4)).not_to have_been_made

      next_hour!
      second = slice!

      # The page read last is read again, then the two that follow it.
      expect(second).to have_attributes(outcome: :complete, pages: 3, cards: 4)
      expect(walk_requests(3)).to have_been_made.twice
      expect(walk.reload).to have_attributes(status: "complete", pages_read: 6, cards_seen: 10, lowest_id: 101, slices: 2, restarts: 0)
      expect(walk.completed_at).to eq(walk_clock.call)
      expect(card_ids).to eq((101..110).to_a)
    end

    it "keeps of a card its ID, address, title, picture, the picture's date, its kind and its button, and no price" do
      stub_walk_catalogue([ [ { id: 110, button: "Add To Cart", title: "【IN-STOCK】Stand-in Studio Figure", categories: "Shop All, Shop All/IN-STOCK" },
                              { id: 109, button: "Out of stock", picture_at: Time.utc(2026, 5, 4, 3, 2, 1) } ] ])
      slice!

      first, second = CatalogCard.order(external_id: :desc).to_a
      expect(first).to have_attributes(
        supplier_id: supplier.id, external_id: "110", url: "https://www.fanaticanimestore.com/product-110/",
        title: "【IN-STOCK】Stand-in Studio Figure", kind: "in_stock", button: "add_to_cart", buyable?: true, sold_out?: false,
        first_seen_walk_id: walk.id, last_seen_walk_id: walk.id, last_complete_walk_id: walk.id
      )
      expect(first.thumbnail_url).to start_with("https://cdn11.bigcommerce.com/").and include("/products/110/")
      expect(second).to have_attributes(kind: "pre_order", button: "out_of_stock", sold_out?: true, first_picture_at: Time.utc(2026, 5, 4, 3, 2, 1))
      expect(CatalogCard.column_names.grep(/price|stock|quantity|summary/)).to be_empty
    end

    it "reads the recorded pages: forty cards with their kinds and buttons" do
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      stub_walk_page(3, walk_page_html([ 21_500 ]))
      slice!

      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 41, stated_total: 5767, lowest_id: 21_500)
      recorded = CatalogCard.where.not(external_id: "21500")
      expect(recorded.group(:kind).count).to eq("pre_order" => 32, "in_stock" => 8)
      expect(recorded.group(:button).count).to eq("choose_options" => 33, "add_to_cart" => 6, "out_of_stock" => 1)
      expect(recorded.where(first_picture_at: nil)).to be_empty
    end

    it "asks for catalogue pages only, and writes cards and its own row and nothing else" do
      product = create(:product, :published, supplier: supplier, external_id: "108", source_url: "https://www.fanaticanimestore.com/product-108/",
                                             consecutive_not_found: 2, first_seen_at: t0 - 3.days, last_seen_at: t0 - 1.day)
      before_walk = product.reload.attributes
      checkpoint = supplier.reload.last_sync_checkpoint
      walk

      2.times do
        slice!
        next_hour!
      end

      expect(walk.reload).to be_complete
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.to_s }.uniq)
        .to all(match(%r{\Ahttps://www\.fanaticanimestore\.com:443/(robots\.txt|shop-all/\?(page=\d&)?sort=newest)\z}))
      expect(Product.count).to eq(1)
      expect(product.reload.attributes).to eq(before_walk)
      expect([ SyncRun.count, ProductChange.count, ProductSnapshot.count ]).to eq([ 0, 0, 0 ])
      expect(supplier.reload).to have_attributes(last_sync_checkpoint: checkpoint, last_successful_sync_at: nil)
    end

    it "keeps the interval between its requests" do
      slice!

      # robots.txt and three pages, each ten seconds after the one before it
      # on the supplier's host (the spec's time stands still, so the waits add up).
      expect(NetworkStubs.sleeps).to eq([ 10.0, 20.0, 30.0 ])
      expect(HttpThrottle.find_by!(host: "www.fanaticanimestore.com").next_request_at).to eq(t0 + 40.seconds)
    end

    it "reads nothing past minute 25, and no page after it" do
      walk
      travel_to(Time.utc(2026, 12, 23, 10, 20))
      # 10:20: the pages of 10:20 and 10:24 are begun, none at 10:28.
      expect(slice!).to have_attributes(outcome: :read, pages: 2)

      travel_to(Time.utc(2026, 12, 23, 11, 25))
      @walk_elapsed = 0
      expect(slice!).to have_attributes(outcome: :too_late, pages: 0)
      travel_to(Time.utc(2026, 12, 23, 11, 24, 59))
      expect(slice!).to have_attributes(outcome: :read, pages: 1)
      expect(walk.reload).to have_attributes(pages_read: 3, slices: 2)
    end

    it "does not count a card without an ID as a card, and keeps none of it" do
      stub_walk_catalogue([ [ 110, { id: 109, no_id: true } ] ])
      slice!

      expect(walk.reload).to have_attributes(cards_seen: 1, cards_without_id: 1)
      expect(card_ids).to eq([ 110 ])
    end
  end

  describe "resuming" do
    before do
      stub_walk_catalogue(catalogue)
      slice!
      next_hour!
      WebMock.reset!
      stub_fnc_robots
    end

    it "misses no card that moved across a page boundary between two slices" do
      # 110 and 109 are gone: every card stands a page earlier.
      stub_walk_catalogue([ [ 108, 107 ], [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ], seconds: 120)

      expect(slice!).to have_attributes(outcome: :complete, cards: 4)

      # Page 3 showed no card the walk had seen, so the page before it was read again.
      expect(walk_requests(3)).to have_been_made.twice
      expect(walk_requests(2)).to have_been_made.once
      expect(walk_requests(1)).not_to have_been_made
      expect(card_ids).to eq((101..110).to_a)
      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 10, restarts: 0)
    end

    it "goes on from the page read last where that still shows a card it has seen" do
      # 110 is gone: one card moved up across each boundary.
      stub_walk_catalogue([ [ 109, 108 ], [ 107, 106 ], [ 105, 104 ], [ 103, 102 ], [ 101 ] ])

      expect(slice!).to have_attributes(outcome: :complete, cards: 4)
      expect(walk_requests(2)).not_to have_been_made
      expect(card_ids).to eq((101..110).to_a)
    end

    it "begins at the first page again where neither page shows a card it has seen" do
      # 110 to 107 are gone: page 3 and page 2 show only what was never seen.
      stub_walk_catalogue([ [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ])

      expect(slice!).to have_attributes(outcome: :read)
      expect(walk.reload).to have_attributes(status: "open", restarts: 1, last_page_url: fnc_catalog_url(1), previous_page_url: nil)
      expect(walk_requests(1)).to have_been_made.once

      next_hour!
      expect(slice!).to have_attributes(outcome: :complete)
      expect(card_ids).to eq((101..110).to_a)
    end

    it "takes a page that lists nothing any more, or is gone, for one that shows no such card" do
      stub_walk_catalogue([ [ 108, 107 ], [ 106, 105 ] ])
      stub_request(:get, fnc_catalog_url(3)).to_return(status: 200, body: walk_page_html([]))

      expect(slice!).to have_attributes(outcome: :complete)
      expect(walk.reload).to have_attributes(status: "complete", errors_in_a_row: 0, last_error: nil)

      other = create(:fnc_supplier, slug: "other", name: "Other")
      gone = CatalogWalk.create!(supplier: other, status: "open", started_by: "spec", started_at: t0, last_page_url: fnc_catalog_url(3), previous_page_url: fnc_catalog_url(2))
      stub_request(:get, fnc_catalog_url(3)).to_return(status: 404, body: "Not found")
      described_class.new(other, gone, clock: walk_clock).call
      # Neither page proved a place: the walk began at the first page again.
      expect(gone.reload).to have_attributes(restarts: 1, errors_in_a_row: 0, last_error: nil)
      expect(walk_requests(1)).to have_been_made.once
    end

    it "never asks for an address the site did not give" do
      stub_walk_catalogue([ [ 108, 107 ], [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ])
      slice!

      given = [ supplier.adapter_instance.catalog_start_url, *(2..5).map { |number| fnc_catalog_url(number) } ]
      asked = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.to_s.sub(":443", "") }
      expect(asked - [ "https://www.fanaticanimestore.com/robots.txt" ]).to all(satisfy { |url| given.any? { |address| WebMock::Util::URI.normalize_uri(address).to_s.sub(":443", "") == url } })
    end
  end

  describe "a refusal" do
    it "blocks the walk at a 403, keeps what it read, and reads nothing until a person resumes it" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(2)).to_return(status: 403, body: "Forbidden")

      expect(slice!).to have_attributes(outcome: :blocked, pages: 1, error: "Http::BlockedError")
      expect(walk.reload).to have_attributes(status: "blocked", last_error: "Http::BlockedError", pages_read: 1, cards_seen: 2)
      expect(walk.blocked_at).to be_present
      # One request, no retry.
      expect(walk_requests(2)).to have_been_made.once

      next_hour!
      WebMock.reset!
      expect(described_class.after_sync(supplier, sync_run, clock: walk_clock)).to be_nil
      expect(a_request(:any, /.*/)).not_to have_been_made

      stub_fnc_robots
      stub_walk_catalogue(catalogue)
      walk.resume!(by: "spec")
      expect(described_class.after_sync(supplier, sync_run, clock: walk_clock)).to have_attributes(outcome: :read)
      expect(walk.reload).to have_attributes(status: "open", resumed_by: "spec", cards_seen: 6)
    end

    it "blocks the walk at a bot challenge" do
      stub_request(:get, fnc_catalog_url(1)).to_return(status: 503, body: "<html><title>Just a moment...</title></html>")

      expect(slice!).to have_attributes(outcome: :blocked, pages: 0)
      expect(walk_requests(1)).to have_been_made.once
      expect(walk.reload).to be_blocked
    end

    it "blocks the walk where robots.txt disallows and no permission is recorded, before any page is asked for" do
      supplier.update!(configuration: supplier.configuration.merge("robots_policy" => "enforce"))
      stub_walk_catalogue(catalogue)

      expect(slice!).to have_attributes(outcome: :blocked, error: "Http::RobotsDisallowedError")
      expect(walk_requests(1)).not_to have_been_made
      expect(walk.reload).to be_blocked
    end

    it "waits for the next business day after a 429, and reads nothing before it" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(2)).to_return(status: 429, body: "Too many requests")

      expect(slice!).to have_attributes(outcome: :rate_limited, error: "Http::RateLimitedError")
      # 10:01 UTC is 11:01 in Berlin: the next business day begins at 23:00 UTC.
      expect(walk.reload).to have_attributes(status: "open", waits_until: Time.utc(2026, 12, 23, 23), last_error: "Http::RateLimitedError")

      WebMock.reset!
      travel_to(Time.utc(2026, 12, 23, 22, 1))
      @walk_elapsed = 0
      expect(slice!).to have_attributes(outcome: :waiting, pages: 0)
      expect(a_request(:any, /.*/)).not_to have_been_made

      stub_fnc_robots
      stub_walk_catalogue(catalogue)
      travel_to(Time.utc(2026, 12, 23, 23, 1))
      expect(slice!).to have_attributes(outcome: :read)
    end
  end

  describe "an error that is no refusal" do
    it "ends the slice, leaves the walk open, and blocks it at the third slice in a row that ends in one" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(2)).to_return(status: 500, body: "Oops")

      expect(slice!).to have_attributes(outcome: :error, pages: 1, error: "Http::StatusError")
      expect(walk.reload).to have_attributes(status: "open", errors_in_a_row: 1, last_error: "Http::StatusError", cards_seen: 2)

      next_hour!
      slice!
      expect(walk.reload).to have_attributes(status: "open", errors_in_a_row: 2)

      next_hour!
      slice!
      expect(walk.reload).to have_attributes(status: "blocked", errors_in_a_row: 3, last_error: "Http::StatusError")
    end

    it "starts the count again with a slice that read without one" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(2)).to_return(status: 500, body: "Oops")
      slice!
      next_hour!
      stub_walk_catalogue(catalogue)

      expect(slice!).to have_attributes(outcome: :read)
      expect(walk.reload).to have_attributes(errors_in_a_row: 0, last_error: "Http::StatusError")
    end

    it "is an error where a page is not the catalogue" do
      stub_request(:get, fnc_catalog_url(1)).to_return(status: 200, body: "<html><body><h1>Down for maintenance</h1></body></html>")

      expect(slice!).to have_attributes(outcome: :error, error: "Suppliers::ParseError")
      expect(walk.reload).to have_attributes(status: "open", cards_seen: 0)
    end

    it "ends the slice and not the hourly entry where something unforeseen goes wrong" do
      stub_walk_catalogue(catalogue)
      allow(Synchronization::CatalogueWalk::Cards).to receive(:upsert).and_raise(NoMethodError, "undefined method")

      expect(slice!).to have_attributes(outcome: :error, error: "NoMethodError", pages: 0)
      expect(walk.reload).to have_attributes(status: "open", errors_in_a_row: 1, last_error: "NoMethodError", pages_read: 0, cards_seen: 0)
    end

    it "is an error where the pagination loops, and the walk is not complete" do
      stub_walk_page(1, walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(2)))
      stub_walk_page(2, walk_page_html([ 108, 107 ], next_page: fnc_catalog_url(1)), seconds: 1)

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError")
      expect(walk.reload).to have_attributes(status: "open", completed_at: nil)
    end
  end

  describe "the end" do
    it "is not reached at a page without a next link that says it does not show the last listing" do
      stub_walk_page(1, walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(2), count: "Showing 1 to 2 of 10"))
      stub_walk_page(2, walk_page_html([ 108, 107 ], count: "Showing 3 to 4 of 10"))

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError")
      expect(walk.reload).to have_attributes(status: "open", completed_at: nil, stated_total: 10, cards_seen: 4)
      expect(CatalogCard.where.not(last_complete_walk_id: nil)).to be_empty
    end

    it "is reached at a page without a next link that says it shows the last listing" do
      stub_walk_page(1, walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(2), count: "Showing 1 to 2 of 4"))
      stub_walk_page(2, walk_page_html([ 108, 107 ], count: "Showing 3 to 4 of 4"))

      expect(slice!).to have_attributes(outcome: :complete)
      expect(walk.reload).to have_attributes(status: "complete", stated_total: 4, cards_seen: 4)
    end

    it "is not reached by a walk that ran out of time on its last page but one" do
      stub_walk_catalogue([ [ 110, 109 ], [ 108, 107 ], [ 106, 105 ], [ 104, 103 ] ])

      expect(slice!).to have_attributes(outcome: :read)
      expect(walk.reload).to be_open
    end
  end

  describe "a person stops the walk while a slice reads" do
    it "writes nothing of the page that was under way and reads no further" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(2)).to_return do
        walk.stop!(by: "spec")
        { status: 200, body: walk_page_html([ 108, 107 ], next_page: fnc_catalog_url(3)) }
      end

      expect(slice!).to have_attributes(outcome: :stopped, pages: 1)
      expect(walk.reload).to have_attributes(status: "stopped", pages_read: 1, cards_seen: 2, slices: 0)
      expect(card_ids).to eq([ 109, 110 ])
      expect(walk_requests(3)).not_to have_been_made
    end

    it "asks for no further page once the walk is stopped between two pages" do
      stub_walk_catalogue(catalogue)
      allow(EventLog).to receive(:info).and_wrap_original do |original, event, **context|
        original.call(event, **context)
        walk.stop!(by: "spec") if event == "walk.page"
      end

      expect(slice!).to have_attributes(outcome: :stopped, pages: 1)
      expect(walk_requests(2)).not_to have_been_made
      expect(walk.reload).to have_attributes(status: "stopped", pages_read: 1, cards_seen: 2)
    end

    it "reads nothing for a stopped walk" do
      stub_walk_catalogue(catalogue)
      walk.stop!(by: "spec")

      expect(slice!).to have_attributes(outcome: :stopped, pages: 0)
      expect(a_request(:any, /.*/)).not_to have_been_made
    end
  end

  describe "the lock" do
    def other_session
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      connection = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      yield connection
    ensure
      connection&.close
    end

    it "reads nothing while another run holds the supplier's lock" do
      stub_walk_catalogue(catalogue)
      walk
      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id})")

        expect(slice!).to have_attributes(outcome: :locked, pages: 0)
      end
      expect(a_request(:any, /.*/)).not_to have_been_made
      expect(walk.reload).to have_attributes(pages_read: 0, slices: 0)
    end

    it "holds the supplier's lock while it reads, and gives it back" do
      taken_elsewhere = nil
      stub_request(:get, fnc_catalog_url(1)).to_return do
        other_session do |connection|
          taken_elsewhere = connection.exec("SELECT pg_try_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id}) AS taken").first["taken"]
        end
        { status: 200, body: walk_page_html([ 110 ]) }
      end
      slice!

      expect(taken_elsewhere).to eq("f")
      other_session do |connection|
        expect(connection.exec("SELECT pg_try_advisory_lock(#{Synchronization::Lock::NAMESPACE}, #{supplier.id}) AS taken").first["taken"]).to eq("t")
      end
    end
  end

  describe ".after_sync, the hourly entry" do
    before { stub_walk_catalogue(catalogue) }

    it "does nothing without an open walk" do
      expect(described_class.after_sync(supplier, sync_run, clock: walk_clock)).to be_nil
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "reads a slice after a run that succeeded, and after one that was partial without a refusal" do
      walk
      expect(described_class.after_sync(supplier, sync_run, clock: walk_clock)).to have_attributes(outcome: :read, pages: 3)

      next_hour!
      partial = sync_run(status: "partial", errors: [ { "scope" => "product", "message" => "HTTP 500", "type" => "Http::StatusError" } ])
      expect(described_class.after_sync(supplier, partial, clock: walk_clock)).to have_attributes(outcome: :complete)
    end

    %w[failed skipped interrupted running].each do |status|
      it "reads nothing after a run that is #{status}" do
        walk
        expect(described_class.after_sync(supplier, sync_run(status: status), clock: walk_clock)).to have_attributes(outcome: :sync_not_ok, pages: 0)
        expect(a_request(:any, /.*/)).not_to have_been_made
        expect(walk.reload).to be_open
      end
    end

    it "blocks the walk where the hour's run was refused, without a request" do
      walk
      refused = sync_run(status: "blocked", errors: [ { "scope" => "catalog", "message" => "HTTP 403", "type" => "Http::BlockedError", "status" => 403 } ])

      expect(described_class.after_sync(supplier, refused, clock: walk_clock)).to have_attributes(outcome: :sync_refused, error: "Http::BlockedError")
      expect(walk.reload).to have_attributes(status: "blocked", last_error: "Http::BlockedError")
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "blocks the walk where the hour's run met a refusal on a product page" do
      walk
      refused = sync_run(status: "partial", errors: [ { "scope" => "product", "message" => "robots", "type" => "Http::RobotsDisallowedError" } ])

      expect(described_class.after_sync(supplier, refused, clock: walk_clock)).to have_attributes(outcome: :sync_refused)
      expect(walk.reload).to be_blocked
    end

    it "lets the walk wait for the next business day where the hour's run was rate-limited" do
      walk
      limited = sync_run(status: "partial", errors: [ { "scope" => "catalog", "message" => "HTTP 429", "type" => "Http::RateLimitedError", "status" => 429 } ])

      expect(described_class.after_sync(supplier, limited, clock: walk_clock)).to have_attributes(outcome: :sync_rate_limited)
      expect(walk.reload).to have_attributes(status: "open", waits_until: Time.utc(2026, 12, 23, 23))
      expect(a_request(:any, /.*/)).not_to have_been_made
    end

    it "is the only caller of a slice, and the task of the hourly synchronisation its only caller" do
      sources = Rails.root.glob("{app,lib,config}/**/*.{rb,rake,yml,erb}").reject { |file| file.to_s.include?("app/services/synchronization/catalogue_walk") }
      callers = sources.select { |file| file.read.match?(/CatalogueWalk\s*\.\s*(after_sync|new)|CatalogueWalk::Cards/) }

      expect(callers.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([ "lib/tasks/suppliers.rake" ])
      expect(Rails.root.join("config/recurring.yml").read).not_to match(/catalogue|walk/i)
    end
  end

  describe "a card seen again" do
    it "keeps the walk that saw it first, takes what the card shows now, and moves its date earlier only" do
      stub_walk_catalogue([ [ { id: 110, picture_at: Time.utc(2026, 6, 1) }, { id: 109, picture_at: Time.utc(2026, 6, 1), button: "Add To Cart" } ] ])
      slice!
      next_hour!
      again = CatalogWalk.start!(supplier, by: "spec")
      stub_walk_catalogue([ [ { id: 110, picture_at: Time.utc(2026, 9, 9), title: "【PRE-ORDER】Renamed" },
                              { id: 109, picture_at: Time.utc(2026, 2, 2), button: "Out of stock", categories: "Shop All" } ] ])
      slice!(again)

      expect(CatalogCard.count).to eq(2)
      expect(CatalogCard.find_by!(external_id: "110")).to have_attributes(
        first_seen_walk_id: walk.id, last_seen_walk_id: again.id, last_complete_walk_id: again.id, title: "【PRE-ORDER】Renamed",
        first_picture_at: Time.utc(2026, 6, 1), last_seen_at: again.reload.completed_at
      )
      expect(CatalogCard.find_by!(external_id: "109")).to have_attributes(first_picture_at: Time.utc(2026, 2, 2), button: "out_of_stock", kind: nil)
      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 2)
    end

    it "counts a card once in a walk that reads it twice" do
      stub_walk_page(1, walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(2)))
      stub_walk_page(2, walk_page_html([ 109, 108 ]))
      slice!

      expect(walk.reload).to have_attributes(cards_seen: 3, pages_read: 2)
    end
  end

  describe "the two counts of a complete walk" do
    it "counts the known listings read lately that the walk did not see" do
      listing = lambda do |id, **attributes|
        create(:product, :published, supplier: supplier, external_id: id.to_s, source_url: "https://www.fanaticanimestore.com/product-#{id}/",
                                     **{ first_seen_at: t0 - 20.days, last_seen_at: t0 - 1.day, last_scraped_at: t0 - 1.day }.merge(attributes))
      end
      listing.call(110)                                      # seen by the walk
      listing.call(90)                                       # known, read lately, not seen
      listing.call(89, last_scraped_at: t0 - 8.days)         # not read lately
      listing.call(88, delisted_at: t0 - 2.days)             # gone
      listing.call(87, consecutive_not_found: 1)             # not found at its last reading
      listing.call(86, first_seen_at: t0 + 1.minute)         # first seen after the walk started
      listing.call(85, last_scraped_at: nil)                 # never read
      other = create(:fnc_supplier, slug: "other", name: "Other")
      create(:product, :published, supplier: other, external_id: "84", first_seen_at: t0 - 20.days, last_scraped_at: t0 - 1.day)
      stub_walk_catalogue([ [ 110, 109 ] ])
      slice!

      expect(walk.reload.known_not_seen).to eq(1)
    end

    it "counts the cards dated later than a card with a higher ID" do
      day = ->(number) { Time.utc(2026, 1, number) }
      stub_walk_catalogue([ [ { id: 110, picture_at: day.call(10) }, { id: 109, picture_at: day.call(9) }, { id: 108, picture_at: day.call(20) } ],
                            [ { id: 107, picture_at: day.call(7) }, { id: 106, picture_at: day.call(8) }, { id: 105, picture_at: day.call(6) } ],
                            [ { id: 104, picture_at: day.call(5) }, { id: 103, picture_at: day.call(5) } ] ])
      slice!

      # 108 is later than 110 and 109; 106 is later than 107. The other five
      # are in order, 103 with the date of 104 among them.
      expect(walk.reload).to have_attributes(status: "complete", dates_out_of_order: 2)
    end

    it "leaves both empty while the walk is not complete" do
      stub_walk_catalogue(catalogue)
      slice!

      expect(walk.reload).to have_attributes(known_not_seen: nil, dates_out_of_order: nil)
    end
  end
end
