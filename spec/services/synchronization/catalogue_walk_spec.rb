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

    it "reads the recorded pages: forty cards with their kinds and buttons, and is not complete 41 cards into a catalogue of 5,767" do
      stub_fnc_catalog(1 => "catalog_page_1.html", 2 => "catalog_page_2.html")
      stub_walk_page(3, walk_page_html([ 21_500 ]))

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError")

      expect(walk.reload).to have_attributes(status: "open", cards_seen: 41, cards_not_kept: 0, stated_total: 5767, lowest_id: 21_500, start_url: fnc_catalog_url(1))
      recorded = CatalogCard.where.not(external_id: "21500")
      expect(recorded.group(:kind).count).to eq("pre_order" => 32, "in_stock" => 8)
      expect(recorded.group(:button).count).to eq("choose_options" => 33, "add_to_cart" => 6, "out_of_stock" => 1)
      expect(recorded.where(first_picture_at: nil)).to be_empty
      expect(recorded.where(url: nil)).to be_empty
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

    it "does not count a card without an ID as a card, keeps none of it, and counts it as not kept" do
      stub_walk_catalogue([ [ 110, { id: 109, no_id: true }, { id: 108, bare: true } ] ])
      slice!

      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 1, cards_not_kept: 2, bears_absence?: false)
      expect(card_ids).to eq([ 110 ])
    end

    it "keeps a card by its ID where its link is not a listing's address, without an address" do
      stub_walk_catalogue([ [ 110, { id: 109, href: "https://www.fanaticanimestore.com/reze-2.0/" } ] ], counted: true)
      slice!

      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 2, cards_not_kept: 0, lowest_id: 109, bears_absence?: true)
      expect(CatalogCard.find_by!(external_id: "109")).to have_attributes(url: nil, title: "【PRE-ORDER】Stand-in Studio Figure 109", kind: "pre_order", last_complete_walk_id: walk.id)
    end

    it "begins at the address it was started with" do
      walk.update!(start_url: fnc_catalog_url(4))
      slice!

      expect(walk_requests(4)).to have_been_made.once
      expect(walk_requests(1)).not_to have_been_made
      expect(card_ids).to eq((101..104).to_a)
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
      gone = create(:catalog_walk, supplier: other, started_at: t0, last_page_url: fnc_catalog_url(3), previous_page_url: fnc_catalog_url(2))
      stub_request(:get, fnc_catalog_url(3)).to_return(status: 404, body: "Not found")
      described_class.new(other, gone, clock: walk_clock).call
      # Neither page proved a place: the walk began at the first page again.
      expect(gone.reload).to have_attributes(restarts: 1, errors_in_a_row: 0, last_error: nil)
      expect(walk_requests(1)).to have_been_made.once
    end

    it "begins again at the address the walk was started with" do
      elsewhere = create(:catalog_walk, supplier: create(:fnc_supplier, slug: "other", name: "Other"), started_at: t0, start_url: fnc_catalog_url(2),
                                        last_page_url: fnc_catalog_url(4), previous_page_url: fnc_catalog_url(3))
      stub_walk_catalogue(catalogue, seconds: 60)

      described_class.new(elsewhere.supplier, elsewhere, clock: walk_clock).call

      expect(elsewhere.reload).to have_attributes(restarts: 1, status: "complete")
      expect(walk_requests(1)).not_to have_been_made
      expect(walk_requests(2)).to have_been_made.once
    end

    it "takes only a card this walk has seen for a place, not one an earlier walk kept" do
      # 110 to 107 are gone; another walk once kept 104 and 103, which page 3 shows now.
      earlier = create(:catalog_walk, :complete, supplier: supplier, started_at: t0 - 3.days, completed_at: t0 - 3.days + 5.hours)
      [ 104, 103 ].each { |id| create(:catalog_card, walk: earlier, external_id: id.to_s) }
      stub_walk_catalogue([ [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ])

      slice!

      expect(walk.reload).to have_attributes(restarts: 1)
      expect(walk_requests(1)).to have_been_made.once
    end

    it "keeps the page before in mind after the page read last was read again" do
      stub_walk_catalogue(catalogue)
      stub_request(:get, fnc_catalog_url(4)).to_return(status: 500, body: "Oops")

      expect(slice!).to have_attributes(outcome: :error, pages: 1)
      expect(walk.reload).to have_attributes(last_page_url: fnc_catalog_url(3), previous_page_url: fnc_catalog_url(2), pages_read: 4)
    end

    it "never asks for an address the site did not give" do
      stub_walk_catalogue([ [ 108, 107 ], [ 106, 105 ], [ 104, 103 ], [ 102, 101 ] ])
      slice!

      given = [ supplier.adapter_instance.catalog_start_url, *(2..5).map { |number| fnc_catalog_url(number) } ]
      asked = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |signature| signature.uri.to_s.sub(":443", "") }
      expect(asked - [ "https://www.fanaticanimestore.com/robots.txt" ]).to all(satisfy { |url| given.any? { |address| WebMock::Util::URI.normalize_uri(address).to_s.sub(":443", "") == url } })
    end
  end

  # Two cards a page, every page stating its place. A listing removed between
  # two requests moves every card after it up by one.
  describe "listings removed while a slice reads" do
    def page(cards, first, total, next_page: nil) = walk_page_html(cards, next_page: next_page && fnc_catalog_url(next_page), count: "Showing #{first} to #{first + cards.size - 1} of #{total}")

    it "finds its place again where a page says the catalogue has fewer listings than the page before it said, and misses no card" do
      # 110 is removed after page 1 was read: 108 moves up into page 1.
      stub_walk_page_in_turn(1, [ page([ 110, 109 ], 1, 10, next_page: 2), page([ 109, 108 ], 1, 9, next_page: 2) ], seconds: 60)
      stub_walk_page(2, page([ 107, 106 ], 3, 9, next_page: 3), seconds: 60)
      stub_walk_page(3, page([ 105, 104 ], 5, 9, next_page: 4), seconds: 60)
      stub_walk_page(4, page([ 103, 102 ], 7, 9, next_page: 5), seconds: 60)
      stub_walk_page(5, page([ 101 ], 9, 9), seconds: 60)

      expect(slice!).to have_attributes(outcome: :complete, pages: 7)

      expect(card_ids).to eq((101..110).to_a)
      expect(walk_requests(1)).to have_been_made.twice
      expect(walk_requests(2)).to have_been_made.twice
      expect(walk_requests(3)).to have_been_made.once
      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 10, stated_total: 9, restarts: 0, pages_read: 7)
    end

    it "keeps nothing of the page that told it, so that what it has seen stays one run from the top" do
      stub_walk_page(1, page([ 110, 109 ], 1, 10, next_page: 2))
      stub_walk_page(2, page([ 107, 106 ], 3, 9, next_page: 3))
      # Page 1 cannot be read again this hour.
      stub_request(:get, fnc_catalog_url(1)).to_return({ status: 200, body: page([ 110, 109 ], 1, 10, next_page: 2) }, { status: 500, body: "Oops" })

      expect(slice!).to have_attributes(outcome: :error)

      expect(card_ids).to eq([ 109, 110 ])
      expect(walk.reload).to have_attributes(last_page_url: fnc_catalog_url(1), previous_page_url: nil, cards_seen: 2, pages_read: 2, stated_total: 10)
    end

    it "finds its place again each time listings are removed, also while it turns back" do
      # 110 goes after page 1, 109 after the walk was back on page 1.
      stub_walk_page_in_turn(1, [ page([ 110, 109 ], 1, 10, next_page: 2), page([ 109, 108 ], 1, 9, next_page: 2), page([ 108, 107 ], 1, 8, next_page: 2) ], seconds: 30)
      stub_walk_page_in_turn(2, [ page([ 107, 106 ], 3, 9, next_page: 3), page([ 106, 105 ], 3, 8, next_page: 3) ], seconds: 30)
      stub_walk_page(3, page([ 104, 103 ], 5, 8, next_page: 4), seconds: 30)
      stub_walk_page(4, page([ 102, 101 ], 7, 8), seconds: 30)

      expect(slice!).to have_attributes(outcome: :complete)

      # Page 1, page 2 (9 < 10), page 1 again, page 2 (8 < 9), page 1 again, page 2, 3, 4.
      expect(walk_requests(1)).to have_been_made.times(3)
      expect(walk_requests(2)).to have_been_made.times(3)
      expect(card_ids).to eq((101..110).to_a)
      expect(walk.reload).to have_attributes(status: "complete", restarts: 0, pages_read: 8)
    end

    it "is taken up from its place by the next slice where the slice's time was up" do
      stub_walk_page(1, page([ 110, 109 ], 1, 10, next_page: 2))
      stub_walk_page_in_turn(2, [ page([ 108, 107 ], 3, 10, next_page: 3), page([ 107, 106 ], 3, 9, next_page: 3) ])
      # 110 is removed before the third page is read, and the slice ends with it.
      stub_walk_page(3, page([ 105, 104 ], 5, 9, next_page: 4))
      stub_walk_page(4, page([ 103, 102 ], 7, 9, next_page: 5))
      stub_walk_page(5, page([ 101 ], 9, 9))

      expect(slice!).to have_attributes(outcome: :read, pages: 3)
      expect(walk.reload).to have_attributes(last_page_url: fnc_catalog_url(2), previous_page_url: fnc_catalog_url(1), cards_seen: 4)
      expect(walk_requests(2)).to have_been_made.once

      2.times do
        next_hour!
        slice!
      end

      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 10, restarts: 0)
      expect(walk_requests(2)).to have_been_made.twice
      expect(card_ids).to eq((101..110).to_a)
    end

    it "begins at the first page again where so many were removed that no page shows a card it has seen, and once" do
      # 110, 109 and 108 go after page 1; 101 goes while the walk turns back.
      stub_walk_page_in_turn(1, [ page([ 110, 109 ], 1, 10, next_page: 2), page([ 107, 106 ], 1, 6, next_page: 2) ], seconds: 60)
      stub_walk_page_in_turn(2, [ page([ 105, 104 ], 3, 7, next_page: 3), page([ 105, 104 ], 3, 6, next_page: 3) ], seconds: 60)
      stub_walk_page(3, page([ 103, 102 ], 5, 6), seconds: 60)

      expect(slice!).to have_attributes(outcome: :complete)

      # Page 1, page 2 (7 < 10), page 1 (no card it has seen), then from page 1: 1, 2, 3.
      expect(walk.reload).to have_attributes(status: "complete", restarts: 1, pages_read: 6)
      expect(walk_requests(1)).to have_been_made.times(3)
      expect(walk_requests(2)).to have_been_made.twice
      # 108 and 101 were removed before the walk came to them.
      expect(card_ids).to eq([ *(102..107), 109, 110 ])
    end

    it "reads on where the catalogue grew, or says the same" do
      stub_walk_page(1, page([ 110, 109 ], 1, 10, next_page: 2))
      stub_walk_page(2, page([ 109, 108 ], 3, 11, next_page: 3))
      stub_walk_page(3, page([ 107, 106 ], 5, 11, next_page: 4))

      expect(slice!).to have_attributes(outcome: :read, pages: 3)
      expect(walk_requests(1)).to have_been_made.once
      expect(walk_requests(2)).to have_been_made.once
      expect(walk.reload).to have_attributes(restarts: 0, cards_seen: 5, stated_total: 11)
    end

    it "does not take the total a slice of the hour before was told for what the page before said" do
      stub_walk_page(1, page([ 110, 109 ], 1, 10, next_page: 2))
      stub_walk_page(2, page([ 108, 107 ], 3, 10, next_page: 3))
      stub_walk_page(3, page([ 106, 105 ], 5, 10, next_page: 4))
      slice!
      next_hour!
      # In the hour between, 110 was removed: page 3 read again shows it, and nothing shrank since.
      stub_walk_page(3, page([ 105, 104 ], 5, 9, next_page: 4), seconds: 60)
      stub_walk_page(4, page([ 103, 102 ], 7, 9, next_page: 5), seconds: 60)
      stub_walk_page(5, page([ 101 ], 9, 9), seconds: 60)

      expect(slice!).to have_attributes(outcome: :complete, pages: 3)
      expect(walk_requests(2)).to have_been_made.once
      expect(card_ids).to eq((101..110).to_a)
    end
  end

  describe "a catalogue whose pages do not end" do
    def endless(count: nil)
      stub_request(:get, %r{\Ahttps://www\.fanaticanimestore\.com/shop-all/}).to_return do |request|
        walk_clock_advance(1)
        number = (request.uri.query_values || {}).fetch("page", "1").to_i
        { status: 200, body: walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(number + 1), count: count), headers: { "Content-Type" => "text/html" } }
      end
    end

    it "is read for three times the pages its stated number of listings makes and ten more, and then the slice ends in an error" do
      endless(count: "Showing 1 to 2 of 4")

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError", pages: 16)
      expect(walk.reload).to have_attributes(status: "open", pages_read: 16, cards_seen: 2, errors_in_a_row: 1)
      expect(walk_requests(17)).to have_been_made.once
      expect(walk_requests(18)).not_to have_been_made

      # Every later slice ends at its first page: the third blocks the walk.
      2.times do
        next_hour!
        slice!
      end
      expect(walk.reload).to have_attributes(status: "blocked", pages_read: 16)
      expect(walk_requests(18)).not_to have_been_made
    end

    it "is read for as many pages again each time the walk began at the first page again" do
      endless(count: "Showing 1 to 2 of 4")
      walk.update!(pages_read: 16, restarts: 1)

      expect(slice!).to have_attributes(outcome: :error, pages: 16)
      expect(walk.reload.pages_read).to eq(32)
    end

    it "is read for a fixed number of pages where no page states a number" do
      stub_const("Synchronization::CatalogueWalk::MAX_PAGES_UNTOLD", 4)
      endless

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError", pages: 4)
      expect(walk.reload).to have_attributes(pages_read: 4, stated_total: nil)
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

    it "ends the slice in an error where its own row cannot be written, and leaves on the row what the row had" do
      stub_walk_catalogue(catalogue)
      failed = false
      allow(walk).to receive(:update!).and_wrap_original do |original, changes|
        next original.call(changes) if failed || !changes.key?(:pages_read)

        failed = true
        walk.assign_attributes(changes)
        raise ActiveRecord::RangeError, "out of range"
      end

      result = nil
      expect { result = slice! }.not_to raise_error

      expect(result).to have_attributes(outcome: :error, error: "ActiveRecord::RangeError", pages: 0)
      expect(CatalogWalk.find(walk.id)).to have_attributes(status: "open", pages_read: 0, cards_seen: 0, slices: 1, errors_in_a_row: 1, last_error: "ActiveRecord::RangeError")
      expect(CatalogCard.count).to eq(0)
    end

    it "is an error, and no exception, where even the slice's end cannot be written" do
      stub_walk_catalogue(catalogue)
      allow(walk).to receive(:reload).and_wrap_original do |original|
        raise ActiveRecord::ConnectionNotEstablished, "gone" if walk.pages_read.positive?

        original.call
      end

      result = nil
      expect { result = slice! }.not_to raise_error
      expect(result).to have_attributes(outcome: :error, error: "ActiveRecord::ConnectionNotEstablished")
    end

    it "takes a total the column cannot hold for no total, and reads on" do
      stub_walk_page(1, walk_page_html([ 110, 109 ], next_page: fnc_catalog_url(2), count: "Showing 1 to 2 of 99999999999999999999"))
      stub_walk_page(2, walk_page_html([ 108, 107 ]))

      expect(slice!).to have_attributes(outcome: :complete, error: nil)
      expect(walk.reload).to have_attributes(status: "complete", stated_total: nil, cards_seen: 4, bears_absence?: false)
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

    # The review's case: page 1 states 2000, page 2 has neither a next link nor a count.
    it "is not reached far short of what the catalogue said it has, and the walk is no basis for anything" do
      stub_walk_page(1, walk_page_html((1981..2000).to_a.reverse, next_page: fnc_catalog_url(2), count: "Showing 1 to 20 of 2000"), seconds: 1)
      stub_walk_page(2, walk_page_html((1961..1980).to_a.reverse), seconds: 1)

      expect(slice!).to have_attributes(outcome: :error, error: "Synchronization::IncompleteScanError")
      expect(walk.reload).to have_attributes(status: "open", completed_at: nil, cards_seen: 40, stated_total: 2000, errors_in_a_row: 1)
      expect(CatalogCard.where.not(last_complete_walk_id: nil)).to be_empty
      expect(CatalogWalk.absence_basis(supplier)).to be_nil

      # The page is no end the next hour either: the third such slice blocks the walk.
      2.times do
        next_hour!
        slice!
      end
      expect(walk.reload).to have_attributes(status: "blocked", last_error: "Synchronization::IncompleteScanError")
    end

    it "is reached with room for the listings published while the walk read: 38 cards of 40, not 37" do
      last_page = ->(cards) { walk_page_html(cards, count: nil) }
      stub_walk_page(1, walk_page_html((21..40).to_a.reverse, next_page: fnc_catalog_url(2), count: "Showing 1 to 20 of 40"), seconds: 1)
      stub_walk_page(2, last_page.call((4..20).to_a.reverse), seconds: 1)
      expect(slice!).to have_attributes(outcome: :error)
      expect(walk.reload).to have_attributes(status: "open", cards_seen: 37)

      next_hour!
      stub_walk_page(2, last_page.call((3..20).to_a.reverse), seconds: 1)
      expect(slice!).to have_attributes(outcome: :complete)
      expect(walk.reload).to have_attributes(status: "complete", cards_seen: 38, stated_total: 40)
    end

    it "counts the cards it could not keep among those it read" do
      stub_walk_page(1, walk_page_html([ 110, 109, { id: 108, bare: true } ], count: "Showing 1 to 3 of 3"))

      expect(slice!).to have_attributes(outcome: :complete)
      expect(walk.reload).to have_attributes(cards_seen: 2, cards_not_kept: 1)
    end

    it "is not reached by a walk a person stopped at that very moment" do
      stub_walk_catalogue([ [ 110, 109 ] ])
      allow(Synchronization::CatalogueWalk::Counts).to receive(:known_not_seen).and_call_original
      allow(EventLog).to receive(:info).and_wrap_original do |original, event, **context|
        original.call(event, **context)
        CatalogWalk.where(id: walk.id).update_all(status: "stopped", stopped_at: Time.current, stopped_by: "spec") if event == "walk.page"
      end

      expect(slice!).to have_attributes(outcome: :stopped)
      expect(walk.reload).to have_attributes(status: "stopped", completed_at: nil, slices: 0)
      expect(CatalogCard.where.not(last_complete_walk_id: nil)).to be_empty
      expect(Synchronization::CatalogueWalk::Counts).not_to have_received(:known_not_seen)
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

    it "keeps the title, the picture and the address a card no longer shows, and takes the address and the button it shows now" do
      stub_walk_catalogue([ [ { id: 110, button: "Add To Cart" }, 109 ] ])
      slice!
      before = CatalogCard.find_by!(external_id: "110").attributes.slice("title", "thumbnail_url", "url")
      next_hour!
      again = CatalogWalk.start!(supplier, by: "spec")
      bare = walk_card_html(id: 110, button: nil, href: "https://www.fanaticanimestore.com/reze-2.0/").sub(/<h3 class="card-title">.*?<\/h3>/m, "").sub(/<img[^>]*>/, "").sub(/ data-name="[^"]*"/, "")
      moved = walk_card_html(id: 109, href: "https://www.fanaticanimestore.com/product-109-renamed/")
      stub_walk_page(1, walk_page_html([]).sub('<ul class="productGrid">', %(<ul class="productGrid">#{bare}#{moved})))
      slice!(again)

      expect(again.reload).to be_complete
      expect(CatalogCard.find_by!(external_id: "110")).to have_attributes(**before, button: nil, last_seen_walk_id: again.id)
      expect(CatalogCard.find_by!(external_id: "109")).to have_attributes(url: "https://www.fanaticanimestore.com/product-109-renamed/")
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
