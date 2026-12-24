require "rails_helper"

# The panel "Catalogue walk" of the synchronisation page (#114, part 2): what
# the database says of the walk, and no control.
RSpec.describe "Admin catalogue walk panel", type: :request do
  let(:now) { Time.utc(2026, 12, 23, 12, 0) }
  let!(:fnc) { create(:fnc_supplier) }
  let!(:retired) { create(:supplier, slug: "retired", name: "Retired Supplier", active: false) }

  around { |example| travel_to(now) { example.run } }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def panel = page.at_css("section#catalogue-walk-fnc")
  def panel_text = panel.text.squish

  # Whatever the walk's state, the panel has no control: no form, no button,
  # no link, no field.
  def show!
    get "/admin/sync_runs"
    expect(response).to have_http_status(:ok)
    expect(panel.css("form, button, a, input, select")).to be_empty
  end

  it "says that there is no walk yet, how one is started, and that nothing is called missing" do
    show!

    expect(panel.at_css("h2").text.squish).to eq("Catalogue walk fnc")
    expect(panel_text).to include('bin/rails "suppliers:catalogue[fnc]"', "No walk yet.", "No walk is complete yet.",
                                  "“Not on the catalogue” is said of nothing: that takes two complete walks of the last 30 days that began at the same address, were told how many listings there are and kept every card.")
    expect(panel.at_css("#walk-check-fnc")).to be_nil
  end

  it "shows a walk that was started and has read nothing" do
    create(:catalog_walk, supplier: fnc, started_at: now - 20.minutes)
    show!

    expect(panel.at_css(".badge").text).to eq("open")
    expect(panel_text).to include("The next hourly synchronisation reads its first pages.")
    expect(panel.at_css("#walk-pages-fnc").text).to eq("0")
    expect(panel.at_css("#walk-lowest-fnc").text).to eq("—")
  end

  it "shows a walk under way: pages, cards of what the catalogue states, the lowest ID" do
    create(:catalog_walk, supplier: fnc, started_at: now - 3.hours, last_read_at: now - 50.minutes, pages_read: 152, slices: 3, cards_seen: 3021,
                          stated_total: 5767, lowest_id: 14_233)
    show!

    expect(panel_text).to include("Under way since 2026-12-23 09:00 UTC, last read 2026-12-23 11:10 UTC.")
    expect(panel.at_css("#walk-pages-fnc").text).to eq("152")
    expect(panel.at_css("#walk-cards-fnc").text.squish).to eq("3,021 of 5,767 the catalogue states")
    expect(panel.at_css("#walk-lowest-fnc").text).to eq("14233")
    expect(panel.at_css(".note")).to be_nil
  end

  it "shows a blocked walk with the class of its error, and that a person resumes it" do
    create(:catalog_walk, :blocked, supplier: fnc, blocked_at: now - 2.hours, last_error_at: now - 2.hours, pages_read: 40, cards_seen: 800)
    show!

    expect(panel.at_css(".badge").text).to eq("blocked")
    expect(panel.at_css(".badge")["class"]).to include("badge-error")
    expect(panel_text).to include("Blocked since 2026-12-23 10:00 UTC. Nothing is read until a person resumes it, once the reason is known.")
    expect(panel.at_css(".note.note-error").text.squish).to eq("Last error: Http::BlockedError, 2026-12-23 10:00 UTC.")
  end

  it "shows a walk that waits after the supplier limited the rate, and one that kept failing" do
    walk = create(:catalog_walk, supplier: fnc, pages_read: 10, waits_until: Time.utc(2026, 12, 23, 23), last_error: "Http::RateLimitedError", last_error_at: now - 1.hour)
    show!
    expect(panel_text).to include("Waits until 2026-12-23 23:00 UTC: the supplier limited the rate.")

    walk.update!(waits_until: nil, last_error: "Http::StatusError", errors_in_a_row: 2)
    show!
    expect(panel.at_css(".note.note-review").text.squish).to eq("Last error: Http::StatusError, 2026-12-23 11:00 UTC, 2 portions in a row.")
  end

  it "shows the three counts of a complete walk, and how old it is" do
    create(:catalog_walk, :complete, supplier: fnc, started_at: now - 3.days - 6.hours, completed_at: now - 3.days, pages_read: 291, slices: 6,
                                     cards_seen: 5767, stated_total: 5767, lowest_id: 1203, known_not_seen: 2, dates_out_of_order: 37)
    show!

    expect(panel.at_css(".badge").text).to eq("complete")
    expect(panel.css("#walk-check-fnc dd").map { |cell| cell.text.squish }).to eq(
      [ "5,767", "2 near 0 where the catalogue holds every listing", "37 their pictures were replaced" ]
    )
    expect(panel.at_css("#walk-absence-fnc").text.squish).to eq(
      "The latest complete walk ended 3 days ago. “Not on the catalogue” is said of nothing: that takes two complete walks of the last 30 days that began at the same address, were told how many listings there are and kept every card."
    )
    expect(panel.at_css("#walk-check-fnc .note")).to be_nil
    expect(panel.at_css("#walk-not-kept-fnc")).to be_nil
  end

  it "says of a complete walk that read a card it could not keep, or was told no total, that it cannot bear “not on the catalogue”" do
    create(:catalog_walk, :complete, supplier: fnc, started_at: now - 9.days, completed_at: now - 8.days)
    lossy = create(:catalog_walk, :complete, supplier: fnc, started_at: now - 2.days, completed_at: now - 1.day - 2.hours, cards_not_kept: 1)
    show!

    expect(panel.at_css("#walk-not-kept-fnc").text.squish).to eq("1 no ID could be read")
    expect(panel.at_css("#walk-check-fnc .note.note-review").text.squish).to eq(
      "This walk cannot bear “not on the catalogue”: it read 1 card it could not keep, and such a card may be any listing."
    )
    expect(panel.at_css("#walk-absence-fnc").text.squish).to include("“Not on the catalogue” is said of nothing")

    lossy.update!(cards_not_kept: 0, stated_total: nil)
    show!
    expect(panel.at_css("#walk-check-fnc .note").text.squish).to eq("This walk cannot bear “not on the catalogue”: no page said how many listings the catalogue has.")
  end

  it "says that a listing neither of two complete walks saw is not on the catalogue, and keeps the counts of the complete walk beside a later one" do
    create(:catalog_walk, :complete, supplier: fnc, started_at: now - 9.days, completed_at: now - 8.days, cards_seen: 5700, known_not_seen: 1, dates_out_of_order: 30)
    create(:catalog_walk, :complete, supplier: fnc, started_at: now - 2.days, completed_at: now - 1.day - 2.hours, cards_seen: 5767, known_not_seen: 2, dates_out_of_order: 37)
    create(:catalog_walk, :stopped, supplier: fnc, started_at: now - 3.hours, stopped_at: now - 1.hour, pages_read: 12, cards_seen: 240)
    show!

    expect(panel.at_css(".badge").text).to eq("stopped")
    expect(panel.at_css("#walk-cards-fnc").text.squish).to eq("240")
    expect(panel.css("#walk-check-fnc dd").first.text.squish).to eq("5,767")
    expect(panel.at_css("#walk-absence-fnc").text.squish).to eq(
      "The latest complete walk ended 1 day ago. Two complete walks of the last 30 days: a listing known before the older of them began, which neither saw, is not on the catalogue."
    )
  end

  it "has one heading of the page, and a supplier that is not active has no panel" do
    create(:catalog_walk, :blocked, supplier: fnc)
    show!

    expect(page.at_css("section#catalogue-walk-retired")).to be_nil
    expect(page.css("h1").size).to eq(1)
  end

  it "reads the database only: no request, no job, and nothing written" do
    create(:catalog_walk, supplier: fnc, pages_read: 3, cards_seen: 60)
    before = [ CatalogWalk.order(:id).map(&:attributes), CatalogCard.count, SyncRun.count, Product.count ]
    show!

    expect(a_request(:any, /.*/)).not_to have_been_made
    expect(enqueued_jobs).to be_empty
    expect([ CatalogWalk.order(:id).map(&:attributes), CatalogCard.count, SyncRun.count, Product.count ]).to eq(before)
  end

  it "shows nobody's name" do
    create(:catalog_walk, :stopped, supplier: fnc, started_by: "somebody-who-started", stopped_by: "somebody-who-stopped")
    show!

    expect(panel_text).not_to include("somebody")
  end

  it "names no colour of Tailwind's palette, no style and no script" do
    source = Rails.root.join("app/views/admin/sync_runs/_catalogue_walk.html.erb").read
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

    expect(source.scan(palette)).to be_empty
    expect(source).not_to match(/style=|<script|data-controller/)
  end
end
