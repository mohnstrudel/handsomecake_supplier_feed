require "rails_helper"

# The dashboard (#77, PR 2; #111, step 2; docs/design/README.md, "The dashboard"): what
# the database knows, through its readers, each number linked to the list
# that shows exactly it. Nothing on it asks a model, the shop, Seal or the
# supplier, and nothing is written.
RSpec.describe "Admin dashboard", type: :request do
  # The application runs jobs on the in-process :async adapter; in specs they are only recorded.
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:t0) { Time.utc(2026, 11, 20, 12, 0) }
  let(:now) { t0 + 6.hours }
  let(:fnc) { create(:fnc_supplier, last_successful_sync_at: now - 20.minutes) }

  around { |example| travel_to(now) { example.run } }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def page_text = page.at_css("main").text.squish
  def at(id) = page.at_css("##{id}")
  def text_of(id) = at(id).text.squish
  def row(product) = at("latest-#{product.id}")
  def section(id) = page.at_css("section[aria-labelledby='#{id}']")

  # The number the list behind a link shows.
  def listed(href)
    get href
    expect(response).to have_http_status(:ok)
    page.text.squish[/([\d,]+) results?\b/, 1].delete(",").to_i
  end

  def run(status, mode: "incremental", at: now - 20.minutes, supplier: fnc, **attributes)
    create(:sync_run, supplier: supplier, mode: mode, status: status, started_at: at, finished_at: (at + 1.minute unless status == "running"), **attributes)
  end

  def key_figures
    section("key-figures").css("ul > li > a").map { |link| [ link.at_css(".stat-label").text, link.at_css(".stat-value").text, link["href"] ] }
  end

  # The rows of "Waits for a person": the reason, its number, the list behind it.
  def attention_rows
    section("waits").css("tbody tr").map { |row| [ row.at_css(".mark-wait").text, row.at_css(".dash-count").text.to_i, row.at_css(".waits-link")["href"] ] }
  end

  def attention_names(reason) = section("waits").css("tr[data-reason='#{reason}'] .dash-names a").map { |link| [ link.text, link["href"] ] }

  # A cell of a label strip: its number, its link, its note.
  def strip(id)
    section(id).css("dl > div").to_h do |cell|
      link = cell.at_css("a")
      [ cell.at_css("dt").text, [ cell.at_css("dd").text.strip, link&.[]("href"), cell.at_css(".number-note")&.text&.squish ] ]
    end
  end

  def table_rows = at("ai-days").css("tbody tr").map { |row| row.css("th, td").map { |cell| cell.text.squish } }

  it "renders an empty installation" do
    get "/admin"

    expect(response).to have_http_status(:ok)
    expect(page.css("h1").map(&:text)).to eq([ "Dashboard" ])
    expect(key_figures).to eq([
      [ "wait for you", "0", "/admin/imports?state=review" ], [ "preparation failed", "0", "/admin/imports?state=failed" ],
      [ "ready, not in the shop", "0", "/admin/imports?shop=no&state=ready" ], [ "in the shop", "0", "/admin/imports?shop=yes" ],
      [ "USD model cost today", "0.00", "#ai" ]
    ])
    # Nothing waits: no tape and no yellow figure.
    expect(section("waits").text.squish).to eq("Waits for a person Nothing waits for a person.")
    expect(section("waits").css("a")).to be_empty
    expect(page.css("main .tape, main .mark-wait, main .stat-wait")).to be_empty
    expect(section("on-offer").text.squish).to start_with("On offer, though the supplier no longer delivers The shop's stock was never read, so this says nothing yet.")
    expect(section("on-offer").css("table, .dash-none")).to be_empty
    expect(text_of("status-sync")).to eq("Supplier listings — never read")
    expect(text_of("status-run")).to eq("Scheduled run — no run recorded")
    expect(text_of("status-shop")).to eq("Shop's stock — shop not connected")
    expect(text_of("mode")).to eq("The scheduled run is off: it prepares nothing and writes nothing.")
    expect(at("mode-note")).to be_nil
    expect(table_rows.size).to eq(7)
    expect(table_rows.map { |row| row.drop(1) }.uniq).to eq([ [ "no record", "—", "—" ] ])
    expect(page.css("svg .chart-bar")).to be_empty
    expect(strip("supplier-catalog").values.map(&:first).uniq).to eq([ "0" ])
    expect(page_text).to include("No products yet.", "No synchronisation has run yet.", "No suppliers.")
    expect(at("last-failure")).to be_nil
  end

  it "gives every card and group a heading under the one title, and the page's action" do
    fnc

    get "/admin"

    expect(page.css("h1").size).to eq(1)
    expect(page.css("main h2").map { |heading| heading.text.squish }).to eq(
      [ "Key figures", "Waits for a person", "On offer, though the supplier no longer delivers", "Latest products", "Automation", "Model cost", "More numbers", "Recent syncs", "Suppliers" ]
    )
    expect(page.css("main h3").first(2).map { |heading| heading.text.squish }).to eq([ "Supplier catalog", "Shop" ])
    expect(page.css("main section").map { |part| part["aria-labelledby"] }).to all(be_present)
    expect(page.css("main section").map { |part| page.at_css("h2##{part['aria-labelledby']}, h3##{part['aria-labelledby']}") }).to all(be_present)
    expect(page.at_css("header a.btn.btn-primary[href='/admin/products/new']").text.squish).to eq("Import by URL")
  end

  describe "the business day and what is new today" do
    let(:now) { Time.utc(2026, 12, 18, 23, 30) }

    it "shows the business day, which is tomorrow in Berlin, while New today counts the UTC day and says so" do
      create(:product, supplier: fnc, first_seen_at: Time.utc(2026, 12, 18, 0, 0))
      create(:product, supplier: fnc, first_seen_at: Time.utc(2026, 12, 18, 23, 10))
      create(:product, supplier: fnc, first_seen_at: Time.utc(2026, 12, 17, 23, 59, 59))

      get "/admin"

      day = page.at_css("header [title='Counted in Europe/Berlin']")
      expect(day.at_css("time").to_h).to eq("datetime" => "2026-12-19")
      expect(day.text.squish).to eq("Business day 19 Dec 2026")
      expect(day.at_css("[data-controller]")).to be_nil
      expect(text_of("new-today")).to eq("2 new today (UTC day)")
      expect(listed(at("new-today")["href"])).to eq(2)
    end
  end

  describe "the key figures" do
    it "shows each with its label, its number and the list that shows exactly that number" do
      shop_in_every_state
      create(:prepared_product, supplier_product: create(:product, :published), state: "review")
      create_list(:prepared_product, 2, state: "failed")
      create_list(:product, 3, first_seen_at: now.beginning_of_day + 1.hour)

      get "/admin"

      figures = key_figures
      expect(figures).to eq([
        [ "wait for you", "4", "/admin/imports?state=review" ], [ "preparation failed", "3", "/admin/imports?state=failed" ],
        [ "ready, not in the shop", "2", "/admin/imports?shop=no&state=ready" ], [ "in the shop", "7", "/admin/imports?shop=yes" ],
        [ "USD model cost today", "0.00", "#ai" ]
      ])
      # Yellow is what waits for a person: the first figure alone, and only while something does.
      expect(section("key-figures").css("a").map { |link| link["class"] }).to eq([ "stat stat-wait", "stat", "stat", "stat", "stat" ])
      expect(text_of("in-shop")).to eq("7 in the shop 2 active, 2 drafts when last read")
      figures.first(4).each { |label, number, href| expect(listed(href)).to eq(number.to_i), "#{label}: #{href} listed another number" }
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "writes a large number with its delimiter" do
      allow_any_instance_of(Admin::ShopNumbers).to receive(:review).and_return(1234) # rubocop:disable RSpec/AnyInstance

      get "/admin"

      expect(text_of("needs-review")).to eq("1,234 wait for you prepared products to review")
    end
  end

  # The browser writes a time as "03 Dec 2026, 19:47" (local_time_controller.js, en-GB). What the server writes of a
  # day reads the same: the business day, the table of the days, a day's sentence in the chart and the days under its axis.
  describe "a day the server words" do
    let(:now) { Time.utc(2026, 12, 3, 12, 0) }

    it "has two digits, the month's short name and the year, as the times have" do
      get "/admin"

      expect(page.at_css("header time").text).to eq("03 Dec 2026")
      expect(table_rows.map(&:first)).to eq([ "03 Dec 2026", "02 Dec 2026", "01 Dec 2026", "30 Nov 2026", "29 Nov 2026", "28 Nov 2026", "27 Nov 2026" ])
      expect(page.css("svg .chart-day").map { |day| day["aria-label"] }.last(3)).to eq([ "01 Dec 2026: no record", "02 Dec 2026: no record", "03 Dec 2026: no record" ])
      expect(page.css("svg .chart-day text.chart-label").map(&:text)).to eq([ "27 Nov", "28 Nov", "29 Nov", "30 Nov", "01 Dec", "02 Dec", "Today" ])
      # A time is written in UTC for the controller that turns it: every one on the page has it.
      expect(page.css("main time[data-controller]").map { |time| time["data-controller"] }.uniq - [ "local-time" ]).to be_empty
    end
  end

  describe "Waits for a person" do
    it "lists each reason above 0 in its order, with its number and the list that shows exactly that number" do
      shop_in_every_state
      supplier = create(:supplier, last_successful_sync_at: now)
      old, fresh = closed_preorder(supplier: supplier), new_listing(supplier: supplier)
      SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product)
      create_list(:franchise, 2, status: "proposed", origin: "model")
      create(:franchise)
      create_list(:product, 4, supplier: supplier, needs_review: true)
      create(:product, :failed, supplier: supplier)

      get "/admin"

      rows = attention_rows
      expect(rows.map(&:first)).to eq([
        "Failed preparations", "Shop import reviews", "Successor listings to decide", "Franchises to confirm", "In the shop, something open",
        "Manual supplier checks", "Missing full price", "Missing images", "Details not read"
      ])
      expect(rows.map(&:last)).to eq([
        "/admin/imports?state=failed", "/admin/imports?state=review", "/admin/imports?successor=proposed", "/admin/franchises", "/admin/imports?shop=open",
        "/admin/products?flag=needs_review", "/admin/products?flag=unknown_price", "/admin/products?flag=missing_images", "/admin/products?status=failed"
      ])
      numbers = rows.to_h { |label, number, _| [ label, number ] }
      expect(numbers).to include(
        "Failed preparations" => 1, "Shop import reviews" => 3, "Successor listings to decide" => 2, "Franchises to confirm" => 2,
        "In the shop, something open" => 3, "Manual supplier checks" => 4, "Details not read" => 1
      )
      expect(numbers.values).to all(be_positive)
      expect(section("waits").at_css("h2")["class"].split).to include("tape")
      # The names beside a number are the first of the list behind it, and say how many more there are.
      expect(attention_names("details_failed").size).to eq(1)
      expect(section("waits").at_css("tr[data-reason='needs_review'] .dash-names").text.squish).to end_with("and 1 more")
      # The first two rows repeat two key figures: one reader, one link.
      expect(key_figures.to_h { |label, number, href| [ href, number.to_i ] }).to include(rows[0].last => rows[0][1], rows[1].last => rows[1][1])

      rows.reject { |label, _, _| label == "Franchises to confirm" }.each do |label, number, href|
        expect(listed(href)).to eq(number), "#{label}: #{href} listed another number"
      end
      # The franchises' page has no filter and no count: it shows that many to confirm.
      get "/admin/franchises"
      expect(page.css("form[action$='/confirm']").size).to eq(numbers.fetch("Franchises to confirm"))
    end

    # Main or side (#121): two reasons of the distance of side products, each from its one reader.
    describe "for the distance of side products" do
      let(:directory) { Franchises::Directory.new }
      let(:side) { create(:franchise, name: "Side Story") }

      # A side product that waited so long for its turn in the scheduled run.
      def waited(days, **attributes)
        prepared = create(:prepared_product, franchise: side, state: "ready", eligibility: "eligible", **attributes)
        run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 20.days, finished_at: now - 20.days, batch_limit: 1)
        DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: now - days.days)
        prepared
      end

      def idle = section("waits").at_css("[data-sorting-idle]")

      it "counts the franchises nobody sorted once one is main, and links to the page that says the same number" do
        directory.set_standing(create(:franchise, name: "Main Saga"), "main", by: "owner@example.com")
        directory.set_standing(side, "side", by: "owner@example.com")
        create_list(:franchise, 3)
        create(:franchise, name: "Proposed One", status: "proposed", origin: "model")

        get "/admin"

        expect(attention_rows).to eq([ [ "Franchises to confirm", 1, "/admin/franchises" ], [ "Franchises not sorted", 3, "/admin/franchises#sorting" ] ])
        expect(idle).to be_nil
        get "/admin/franchises"
        expect(page.at_css("#sorting [data-unsorted]").text.squish).to start_with("3 franchises are not sorted yet.")
      end

      it "says in a sentence that side products are not spaced out while no franchise is main, and gives no number for it" do
        create_list(:franchise, 3)

        get "/admin"

        expect(attention_rows).to eq([])
        expect(idle.text.squish).to eq("Side products are not spaced out: no franchise is marked as a main franchise yet. Mark your main franchises to change that.")
        expect(idle.at_css("a")["href"]).to eq("/admin/franchises#sorting")
        # The sentence stands in for "Nothing waits for a person.": something does.
        expect(section("waits").text.squish).to start_with("Waits for a person Side products")
        expect(idle["class"]).not_to include("dash-foot-line")

        # Sorting them all as side changes nothing: the sentence stays until one is main.
        Franchise.find_each { |franchise| directory.set_standing(franchise, "side", by: "owner@example.com") }
        get "/admin"
        expect(idle).to be_present
        expect(attention_rows).to eq([])

        directory.set_standing(Franchise.first, "main", by: "owner@example.com")
        get "/admin"
        expect(idle).to be_nil
        expect(section("waits").text.squish).to eq("Waits for a person Nothing waits for a person.")
      end

      it "says it also where only proposed franchises are left, which their \"Confirm\" sorts" do
        create(:franchise, name: "Proposed One", status: "proposed", origin: "model")

        get "/admin"

        expect(idle).to be_present
        expect(attention_rows).to eq([ [ "Franchises to confirm", 1, "/admin/franchises" ] ])
      end

      it "says nothing of the sorting where there is no franchise" do
        get "/admin"
        expect(idle).to be_nil
        expect(section("waits").text.squish).to eq("Waits for a person Nothing waits for a person.")
      end

      it "counts the side products that waited 14 days and are a person's, and links to the list that shows exactly them" do
        directory.set_standing(side, "main", by: "owner@example.com")
        waited(14)
        waited(20)
        waited(13)
        waited(20, hold: "paused")
        waited(20, standing: "main")
        waited(20, state: "review")
        in_shop = waited(20)
        ShopProduct.create!(prepared_product: in_shop, shopify_product_id: "gid://shopify/Product/41", origin: "created", linked_by: "owner@example.com")

        get "/admin"

        row = attention_rows.detect { |label, _, _| label == "Side products that waited 14 days" }
        expect(row).to eq([ "Side products that waited 14 days", 2, "/admin/imports?draft=side_waited_out" ])
        expect(listed(row.last)).to eq(2)
      end

      it "keeps that row while no franchise is main: what waited stays a person's" do
        waited(20)

        get "/admin"

        expect(attention_rows).to eq([ [ "Side products that waited 14 days", 1, "/admin/imports?draft=side_waited_out" ] ])
        # Below a row the sentence is set off by a line.
        expect(idle["class"]).to include("dash-foot-line")
        expect(listed("/admin/imports?draft=side_waited_out")).to eq(1)
      end
    end

    it "leaves a reason with 0 out" do
      create(:product, supplier: fnc, needs_review: true)
      create(:prepared_product, state: "failed")

      get "/admin"

      expect(attention_rows).to eq([ [ "Failed preparations", 1, "/admin/imports?state=failed" ], [ "Manual supplier checks", 1, "/admin/products?flag=needs_review" ] ])
      expect(section("waits").text).not_to include("Nothing waits for a person.")
      expect(section("waits").text).not_to match(/\b0\b/)
    end

    it "names the first three of the list behind each number, cut where a name is long, each a link to its page" do
      named = create(:product, :published, supplier: fnc, original_title: "【PRE-ORDER】A Very Long Name of a Made-up Resin Statue, Museum Edition", needs_review: true)
      prepared = create(:prepared_product, state: "failed", character: "Tide Warden", supplier_product: create(:product, :published, supplier: fnc))

      get "/admin"

      expect(attention_names("failed")).to eq([ [ "Tide Warden", "/admin/products/#{prepared.supplier_product.id}/preparation" ] ])
      expect(attention_names("needs_review")).to eq([ [ "A Very Long Name of a Made-up...", "/admin/products/#{named.id}" ] ])
      expect(section("waits").at_css("tr[data-reason='needs_review'] .dash-names a")["title"]).to eq(named.original_title)
    end
  end

  describe "On offer, though the supplier no longer delivers" do
    let(:keeps) do
      { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP }
    end

    def offered(sku, number, **listing)
      stocked_product(skus: [ sku ], managed: true, origin: "created", now: now, listing: { character: sku.titleize, **listing }).tap do |prepared|
        prepared.update_columns(character: sku.titleize)
        started_with(prepared.shop_variants.sole, 2)
        shop_stated(prepared.shop_variants.sole, number, at: now - 1.hour)
      end
    end

    def cells = section("on-offer").css("tbody tr").map { |row| row.css("td").map { |cell| cell.text.squish } }

    it "shows what the supplier says, what the shop offers and what happens next, and links to the list of exactly these" do
      closed = offered("tide-warden", 2, delisted_at: now - 2.days, availability: "discontinued")
      offered("ember-knight", 1, availability: "out_of_stock")
      offered("lantern-fox", 2, availability: "in_stock")
      offered("marsh-archer", 0, availability: "out_of_stock")

      with_environment(keeps) { get "/admin" }

      expect(cells).to eq([
        [ "Tide Warden", "Listing closed", "2 on offer", "The next scheduled run sets it to 0." ],
        [ "Ember Knight", "Sold out", "1 on offer", "The next scheduled run sets it to 0." ]
      ])
      expect(section("on-offer").at_css("h2")["class"].split).to include("tape")
      expect(section("on-offer").at_css("tbody a")["href"]).to eq("/admin/products/#{closed.supplier_product.id}/preparation#shop")
      expect(at("on-offer-list").text).to eq("Show all 2 in the list")
      expect(at("on-offer-list")["href"]).to eq("/admin/imports?stock=to_zero")
      expect(section("on-offer").text.squish).to include("The shop's stock was read 2026-11-20 17:00 UTC.")
      expect(section("on-offer").text.squish).to end_with("Only products whose stock the app keeps are here. Older products the supplier no longer lists are in Shop inventory. " \
                                                          "Two kinds are in neither: a product with a known listing whose stock nobody took over, and an older one whose listing is still there but sold out.")
      expect(listed("/admin/imports?stock=to_zero")).to eq(2)
      expect(page.css("main tbody").text).to include("Tide Warden", "Ember Knight")
      expect(page.css("main tbody").text).not_to include("Lantern Fox", "Marsh Archer")
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "says why it waits where the check refuses it, and what a person presses where the scheduled run writes no stock" do
      offered("ember-knight", 1, availability: "out_of_stock")

      get "/admin"
      expect(cells.sole.last).to eq('Press "Check stock and prices (dry run)" on its page.')

      PreparedProduct.sole.update_columns(run_requested_at: now - 1.minute)
      with_environment(keeps) { get "/admin" }
      expect(cells.sole.last).to eq("Somebody is working on this product. The scheduled run waits until they are done.")
    end

    it "says of the products a run's limit leaves out that a coming run takes them, in the run's own order" do
      3.times { |index| offered("statue-#{index}", 3 - index, availability: "out_of_stock") }

      with_environment(keeps.merge("IMPORT_AUTOMATION_STOCK_PER_RUN" => "2")) do
        get "/admin"
        expect(cells.map(&:last)).to eq([ "The next scheduled run sets it to 0.", "The next scheduled run sets it to 0.", "A coming scheduled run sets it to 0 (at most 2 products a run)." ])
        expect(Imports::Automation::MaintenanceCheck.new.summary["first"].size).to eq(2)
      end
    end

    it "shows five products and links to all of them" do
      6.times { |index| offered("statue-#{index}", 1, availability: "out_of_stock") }

      get "/admin"

      expect(cells.size).to eq(5)
      expect(at("on-offer-list").text).to eq("Show all 6 in the list")
      expect(listed(at("on-offer-list")["href"])).to eq(6)
    end

    it "has a check instead of the tape where the stock was read and nothing of it is left on offer" do
      offered("lantern-fox", 2, availability: "in_stock")

      get "/admin"

      expect(section("on-offer").at_css("h2")["class"]).to eq("card-title")
      expect(section("on-offer").at_css(".dash-none").text).to eq("None of the products whose stock the app keeps.")
      expect(at("on-offer-list")).to be_nil
    end
  end

  describe "when what runs by itself was last at work" do
    it "tells a fresh synchronisation with its date and time, for the browser to turn into the viewer's zone" do
      fnc
      run("succeeded")

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 17:40 UTC read, 0 new")
      expect(at("status-sync").at_css("time").to_h).to include("datetime" => "2026-11-20T17:40:00Z", "data-controller" => "local-time")
      expect(at("status-sync").at_css(".dash-result")["class"].split).to include("dash-ok")
      expect(at("status-sync").at_css(".dash-result svg")["aria-hidden"]).to eq("true")
      expect(page_text).not_to include("synchronisation running")
    end

    it "says in one line whether everything is up to date, or what is not" do
      shop = { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "IMPORT_AUTOMATION" => "dry_run" }
      summary = -> do
        with_environment(shop) { get "/admin" }
        [ text_of("status-summary"), at("status-summary").at_css(".dash-result")["class"].split.last ]
      end
      fnc
      run("succeeded")
      last = ImportRun.create!(stage: "dry_run", status: "done", trigger: "scheduler", started_at: now - 20.minutes, finished_at: now - 10.minutes, batch_limit: 10)
      variant = shop_stated(stocked_product(managed: true, now: now, listing: { supplier: fnc }).shop_variants.first, 2, at: now - 3.hours)

      expect(summary.call).to eq([ "Everything up to date.", "dash-ok" ])
      expect(section("automation").at_css("#feeds").css(".dash-ok").size).to eq(3)

      variant.update_columns(shop_read_at: now - 3.days)
      expect(summary.call).to eq([ "The shop's stock is out of date.", "dash-review" ])

      fnc.update!(last_successful_sync_at: now - 5.hours)
      ImportRun.where(id: last.id).update_all(counts: { "stock_failed" => 1 })
      expect(summary.call).to eq([ "The supplier's listings are out of date, something went wrong in the last scheduled run, and the shop's stock is out of date.", "dash-warn" ])
    end

    it "says of a partial synchronisation that it was partly successful, linked to the run" do
      fnc
      partial = run("partial")

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 17:40 UTC partly successful")
      expect(at("status-sync").at_css("a[href='/admin/sync_runs/#{partial.id}'] .dash-review")).to be_present
    end

    it "says of a failed synchronisation that the latest run failed, linked to the run" do
      fnc
      run("succeeded", at: now - 80.minutes)
      failed = run("failed")
      run("failed", mode: "refresh", at: now - 5.minutes)

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 17:40 UTC latest run failed")
      expect(at("status-sync").at_css("a[href='/admin/sync_runs/#{failed.id}'] .dash-warn").text).to eq("latest run failed")
    end

    it "says of a supplier that refused that it refused" do
      fnc
      run("blocked")

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 17:40 UTC latest run: supplier refused")
    end

    it "says that the synchronisation is out of date after two hours and a quarter, with the old time's date" do
      fnc.update!(last_successful_sync_at: now - 2.hours - 15.minutes - 1.second)

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 15:44 UTC out of date")
      expect(at("status-sync").at_css(".dash-review").text).to eq("out of date")

      fnc.update!(last_successful_sync_at: now - 2.hours - 15.minutes)
      get "/admin"
      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 15:45 UTC read, 0 new")
    end

    it "says never where a supplier was never synchronised" do
      fnc.update!(last_successful_sync_at: nil)

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings — never read")
      expect(at("status-sync").css("time")).to be_empty
    end

    it "says that a synchronisation is running, beside what the last one came to" do
      fnc
      run("succeeded")
      run("running", mode: "retry", at: now - 1.minute)

      get "/admin"

      expect(text_of("status-sync")).to eq("Supplier listings 2026-11-20 17:40 UTC read, 0 new synchronisation running")
    end

    it "tells the scheduled run: never recorded, its last run, partly done, failed and out of date, and what it did" do
      scheduled = ->(status, at: now - 20.minutes, **attributes) do
        ImportRun.create!(stage: "dry_run", status: status, trigger: "scheduler", started_at: at, finished_at: at + 5.minutes, batch_limit: 10, **attributes)
      end
      shown = -> do
        with_environment("IMPORT_AUTOMATION" => "dry_run") { get "/admin" }
        text_of("status-run")
      end

      expect(shown.call).to eq("Scheduled run — no run recorded yet")

      scheduled.call("done", at: now - 3.hours)
      expect(shown.call).to eq("Scheduled run 2026-11-20 15:00 UTC out of date")

      scheduled.call("done", at: now - 80.minutes)
      expect(shown.call).to eq("Scheduled run 2026-11-20 16:40 UTC nothing was due")
      expect(at("status-run").at_css("a[href='/admin/import_runs'] .dash-ok")).to be_present

      scheduled.call("done", at: now - 60.minutes, counts: { "listings_new" => 2, "products_again" => 1, "drafts_created" => 1, "activations_done" => 2, "stock_written" => 4 })
      expect(shown.call).to eq("Scheduled run 2026-11-20 17:00 UTC 3 prepared, 1 draft created, 2 activated, 4 stock writes")

      scheduled.call("time_box", at: now - 50.minutes)
      expect(shown.call).to eq("Scheduled run 2026-11-20 17:10 UTC ran out of time")

      # A stock write that did not end as planned: never beside a check, and the line over all three says it.
      scheduled.call("done", at: now - 40.minutes, counts: { "listings_new" => 2, "stock_incomplete" => 1, "drafts_waiting" => 3 })
      expect(shown.call).to eq("Scheduled run 2026-11-20 17:20 UTC 1 stock write did not end as planned Waiting: 3 drafts 2 prepared")
      expect(at("status-run").css(".dash-result").map { |part| part["class"].split.last }).to eq(%w[dash-warn dash-review text-muted])
      expect(at("status-run").css("a.dash-results[href='/admin/import_runs']").size).to eq(1)
      expect(text_of("status-summary")).to eq("The supplier's listings were never read and something went wrong in the last scheduled run.")

      scheduled.call("blocked")
      expect(shown.call).to eq("Scheduled run 2026-11-20 17:40 UTC blocked")
      expect(at("status-run").at_css(".dash-warn").text).to eq("blocked")

      # The stage is off: what the last run came to is no alarm.
      get "/admin"
      expect(text_of("status-run")).to eq("Scheduled run 2026-11-20 17:40 UTC blocked")
      expect(at("status-run").css(".dash-warn, .dash-ok, .dash-review")).to be_empty
    end

    it "tells the last reading of the shop's stock, that it is out of date, that there was none, or that no shop is connected" do
      shop = { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
      shown = -> do
        with_environment(shop) { get "/admin" }
        text_of("status-shop")
      end

      expect(shown.call).to eq("Shop's stock — never read")

      variant = shop_stated(stocked_product(managed: true, now: now).shop_variants.first, 2, at: now - 3.hours)
      expect(shown.call).to eq("Shop's stock 2026-11-20 15:00 UTC read")

      variant.update_columns(shop_read_at: now - 2.days - 16.minutes)
      expect(shown.call).to eq("Shop's stock 2026-11-18 17:44 UTC out of date")

      get "/admin"
      expect(text_of("status-shop")).to eq("Shop's stock — shop not connected")
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe "Automation: what the scheduled run may write now" do
    let(:shop) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP } }

    def shown(settings = {})
      with_environment(shop.merge(settings)) { get "/admin" }
      text_of("mode")
    end

    def note = at("mode-note")&.text&.squish
    def stage = at("stage").css("li").map { |rung| [ rung.xpath("text()").text.strip, rung["aria-current"] || rung["class"] ] }

    it "says that the scheduled run is off while no stage is set, or the value is no stage" do
      expect(shown).to eq("The scheduled run is off: it prepares nothing and writes nothing.")
      expect(note).to be_nil
      expect(stage).to eq([ [ "Off", "step" ], [ "Dry runs", nil ], [ "Drafts", nil ], [ "Activate", nil ] ])

      expect(shown("IMPORT_AUTOMATION" => "publish")).to eq("The scheduled run is off: it prepares nothing and writes nothing.")
      expect(note).to eq('IMPORT_AUTOMATION is "publish", which is no stage of this version.')
    end

    it "says what the scheduled run writes, stage by stage and with the stock, and marks the stage and those below it" do
      stock = { "IMPORT_AUTOMATION_STOCK" => "true" }
      expect(shown("IMPORT_AUTOMATION" => "dry_run")).to eq("The scheduled run prepares and makes dry runs. It writes nothing to the shop.")
      expect(stage).to eq([ [ "Off", "ladder-below" ], [ "Dry runs", "step" ], [ "Drafts", nil ], [ "Activate", nil ] ])
      expect(shown({ "IMPORT_AUTOMATION" => "dry_run" }.merge(stock))).to eq("The scheduled run makes dry runs and keeps the stock.")
      expect(shown("IMPORT_AUTOMATION" => "drafts")).to eq("The scheduled run creates drafts.")
      expect(shown({ "IMPORT_AUTOMATION" => "drafts" }.merge(stock))).to eq("The scheduled run creates drafts and keeps the stock.")
      expect(shown("IMPORT_AUTOMATION" => "activate")).to eq("The scheduled run creates and activates drafts.")
      expect(shown({ "IMPORT_AUTOMATION" => "activate" }.merge(stock))).to eq("The scheduled run creates and activates drafts and keeps the stock.")
      expect(shown({ "IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_PRICES" => "true" }.merge(stock))).to eq("The scheduled run creates and activates drafts, keeps the stock, and writes prices and discounts.")
      expect(stage).to eq([ [ "Off", "ladder-below" ], [ "Dry runs", "ladder-below" ], [ "Drafts", "ladder-below" ], [ "Activate", "step" ] ])
      expect(note).to be_nil
    end

    it "says that nothing is written where something is released and IMPORT_AUTOMATION_SHOP does not name the shop, without printing a domain" do
      [ nil, "another-shop.myshopify.com" ].each do |named|
        expect(shown("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SHOP" => named)).to eq("The scheduled run writes nothing to the shop now.")
        expect(note).to eq("IMPORT_AUTOMATION_SHOP does not name the shop, so nothing is written.")
        expect(section("automation").to_html).not_to include("myshopify")
      end
      expect(response.body).not_to include("another-shop")
    end

    it "says that nothing is written while an administrator's stop is in force, and what is written again once it is released" do
      settings = { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_STOCK" => "true" }
      stop = AutomationStop.stop!(by: "owner@example.com")

      expect(shown(settings)).to eq("The scheduled run writes nothing to the shop now.")
      expect(note).to eq("Stopped by an administrator. Release the stop on the page of the scheduled runs.")
      expect(response.body).not_to include("owner@example.com")

      stop.release!(by: "owner@example.com")

      expect(shown(settings)).to eq("The scheduled run creates drafts and keeps the stock.")
      expect(note).to be_nil
    end

    # The limits of the day (Admin::AutomationNumbers): the numbers the page of the scheduled runs shows.
    it "shows how much of each limit of the business day is used, as the page of the scheduled runs counts it, and links to it there" do
      run = ImportRun.create!(stage: "activate", status: "done", trigger: "scheduler", started_at: now - 30.minutes, finished_at: now - 20.minutes, batch_limit: 10)
      [ 25.minutes, 24.minutes, 2.days ].each do |ago|
        prepared = create(:prepared_product)
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: now - ago)
        ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, status: "done", shop_domain: ShopifyHelpers::SHOP, started_at: now - ago, finished_at: now - ago)
      end
      settings = { "IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "2", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "4", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "30" }

      shown(settings)

      expect(%w[drafts activations stock].map { |kind| text_of("limit-#{kind}") }).to eq([ "Drafts 2 of 2 used up", "Activations 0 of 4", "Stock writes 0 of 30" ])
      expect(at("limit-drafts").at_css("progress").to_h).to eq("class" => "meter meter-full", "max" => "2", "value" => "2", "aria-label" => "Drafts today: 2 of 2")
      expect(at("limit-stock").at_css("progress")["class"]).to eq("meter")
      links = %w[drafts activations stock].map { |kind| at("limit-#{kind}").at_css("a")["href"] }
      expect(links).to eq(%w[/admin/import_runs#stage-two /admin/import_runs#stage-three /admin/import_runs#scheduled-stock])
      with_environment(shop.merge(settings)) { get "/admin/import_runs" }
      links.each { |link| expect(at(link.split("#").last)).to be_present, "#{link} leads nowhere" }
      expect(at("stage-two").text.squish).to include("2 attempted today")

      shown(settings.merge("IMPORT_AUTOMATION_PRICES" => "true"))
      expect(text_of("limit-prices")).to eq("Price writes 0 of 30")
      expect(at("limit-prices").at_css("a")["href"]).to eq("/admin/import_runs#scheduled-prices")
    end

    it "says of a limit that is not in use why" do
      shown("IMPORT_AUTOMATION" => "dry_run")

      expect(%w[drafts activations stock].map { |kind| at("limit-#{kind}").at_css("td").text.squish }).to eq([ "Drafts not at this stage", "Activations not at this stage", "Stock writes switched off" ])
      expect(at("limit-prices").at_css("td").text.squish).to eq("Price writes switched off")
    end

    it "offers no way to change a stage, a stop or a switch: the dashboard's only forms queue a synchronisation" do
      fnc
      AutomationStop.stop!(by: "owner@example.com")

      shown("IMPORT_AUTOMATION" => "drafts")

      expect(page.css("main form").map { |form| form["action"][%r{\A[^?]+}] }.uniq).to eq([ "/admin/sync_runs" ])
    end
  end

  describe "Model cost" do
    let(:now) { Time.utc(2026, 12, 15, 12, 0) }
    let(:budgets) { { "AI_DAILY_BUDGET_USD" => "3", "AI_MONTHLY_BUDGET_USD" => "30" } }

    def history
      create(:ai_request, estimated_cost: "0.0412", started_at: now - 2.hours)
      create(:ai_request, estimated_cost: "0.0500", status: "refused", started_at: now - 3.hours)
      create(:ai_request, :reserved, reserved_cost: "0.0500", started_at: now - 1.minute)
      create(:ai_request, status: "cached", estimated_cost: "0", cost_basis: "none", started_at: now - 1.hour)
      create(:ai_request, estimated_cost: "0.8639", started_at: Time.utc(2026, 12, 12, 23, 30))
      create(:ai_request, estimated_cost: "2.0000", started_at: Time.utc(2026, 11, 20, 10, 0))
    end

    def shown(path = "/admin", settings: budgets, headers: {})
      with_environment(settings) { get path, headers: headers }
    end

    it "shows today and the month with what is left, each as text and as a bar" do
      history

      shown

      expect(text_of("ai-today")).to eq("Today 0.1412 of 3.00 USD 2.8588 USD left")
      expect(text_of("ai-month")).to eq("December 1.0051 of 30.00 USD 28.9949 USD left")
      expect(at("ai-today").at_css("progress").to_h).to eq("class" => "meter", "max" => "3.0", "value" => "0.1412", "aria-label" => "Spent today: 0.1412 of 3.00 USD")
      expect(at("ai-month").at_css("progress").to_h).to eq("class" => "meter", "max" => "30.0", "value" => "1.0051", "aria-label" => "Spent this month: 1.0051 of 30.00 USD")
      expect(page.at_css("h2#ai").text.squish).to eq("Model cost")
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "says that a budget is used up, and never shows more than the limit in its bar" do
      history

      shown(settings: { "AI_DAILY_BUDGET_USD" => "0.10", "AI_MONTHLY_BUDGET_USD" => "30" })

      expect(text_of("ai-today")).to eq("Today 0.1412 of 0.10 USD used up")
      expect(at("ai-today").at_css(".text-error-ink").text).to eq("used up")
      expect(text_of("cost-today")).to eq("0.14 USD model cost today budget of 0.10 USD used up, model work is off")
      expect(at("cost-today").at_css(".stat-note")["class"].split).to include("stat-note-bad")
      expect(at("ai-today").at_css("progress").to_h).to include("class" => "meter meter-full", "max" => "0.1", "value" => "0.1")
      expect(at("ai-month").at_css("progress")["class"]).to eq("meter")
      expect(text_of("ai-month")).not_to include("used up")
    end

    it "says no budget for a limit of 0, with a full bar" do
      shown(settings: { "AI_DAILY_BUDGET_USD" => "0", "AI_MONTHLY_BUDGET_USD" => "30" })

      expect(text_of("ai-today")).to eq("Today 0.0000 USD no budget")
      expect(at("ai-today").at_css("progress").to_h).to include("class" => "meter meter-full", "max" => "1.0", "value" => "1.0", "aria-label" => "Spent today: 0.0000 USD, no budget")
    end

    it "says whether model work is on, and why it is off" do
      shown

      expect(text_of("ai-state")).to eq("Model work is off: the AI is switched off in the settings (IMPORT_AI_ENABLED).")
      expect(text_of("cost-today")).to end_with("of 3.00 USD, model work is off")
      expect(section("automation").at_css("a[href='#ai']").text).to eq("off")

      shown(settings: budgets.merge("IMPORT_AI_ENABLED" => "true"))
      expect(text_of("ai-state")).to eq("Model work is off: the AI has no key yet (OPENAI_API_KEY).")
      expect(at("ai-state")["class"].split).to include("note-review")

      shown(settings: budgets.merge("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY))
      expect(text_of("ai-state")).to start_with("Model work is on: content review, analysis, description and translations")
      expect(section("automation").at_css("a[href='#ai']").text).to eq("on")
      expect(response.body).not_to include(AiHelpers::TEST_API_KEY)
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "shows seven days by default, thirty when asked, and seven for any other value" do
      history

      shown
      expect(table_rows.size).to eq(7)
      expect(page.css("svg .chart-day").size).to eq(7)
      switch = page.at_css(".segmented[role='group'][aria-label='Period']")
      expect(switch.css("a").map { |link| [ link.text, link["href"], link["title"], link["aria-current"] ] }).to eq(
        [ [ "7D", "/admin", "Last 7 days", "true" ], [ "30D", "/admin?days=30", "Last 30 days", nil ] ]
      )
      # A link of the switch moves the address with the frame, so that a reload shows the chosen period; and the
      # chosen link is the one the frame's controller gives the focus back to (segmented_controller.js).
      expect(switch.css("a").map { |link| [ link["data-turbo-action"], link["data-segmented-target"] ] }).to eq([ [ "advance", "chosen" ], [ "advance", nil ] ])
      expect(page.at_css("turbo-frame#ai-usage").to_h).to include("data-controller" => "segmented", "data-action" => "turbo:frame-render->segmented#restore")
      expect(switch.ancestors("turbo-frame").map { |frame| frame["id"] }).to eq([ "ai-usage" ])

      shown("/admin?days=30")
      expect(table_rows.size).to eq(30)
      expect(page.css("svg .chart-day").size).to eq(30)
      expect(page.at_css(".segmented").css("a").map { |link| link["aria-current"] }).to eq([ nil, "true" ])
      expect(page.at_css(".segmented").css("a").map { |link| [ link["data-turbo-action"], link["data-segmented-target"] ] }).to eq([ [ "advance", nil ], [ "advance", "chosen" ] ])
      # Thirty bands are narrower than "Today" is long: its label ends with the plot.
      expect(page.css("svg .chart-day").last.at_css("text.chart-label").to_h).to include("x" => "100%", "text-anchor" => "end", "class" => "chart-label chart-label-today")
      expect(page.css("svg .chart-day text.chart-label").map { |text| [ text["x"], text["text-anchor"] ] }.tally).to eq([ "50%", "middle" ] => 4, [ "100%", "end" ] => 1)
      # Thirty days have a scale beside them, seven carry their costs.
      expect(page.css("svg .chart-value")).to be_empty
      expect(page.css("figure svg[aria-hidden='true'] text").map(&:text)).to eq(%w[0.0 0.5 1.0 1.5 2.0 2.5])
      expect(page.at_css("figure figcaption").text).to include("last 30 days")

      %w[abc 8 0 -30 30x 300].each do |value|
        shown("/admin?days=#{value}")
        expect(response).to have_http_status(:ok)
        expect(table_rows.size).to eq(7), "days=#{value}"
      end
    end

    it "shows the days of the chart as a table with the same numbers, newest first, folded" do
      history

      shown

      days = with_environment(budgets) { Ai::Budget.new.daily(7) }
      expect(table_rows).to eq(days.reverse.map do |day|
        [ day.date.strftime("%d %b %Y"), "#{Ai::Cost.format(day.cost)} USD", day.paid.to_s, day.cached.to_s ]
      end)
      expect(table_rows.first).to eq([ "15 Dec 2026", "0.1412 USD", "2", "1" ])
      expect(table_rows[2]).to eq([ "13 Dec 2026", "0.8639 USD", "1", "0" ])
      expect(at("ai-days").name).to eq("details")
      expect(at("ai-days")["open"]).to be_nil
      expect(at("ai-days").at_css("summary").text.squish).to eq("The days as a table")
      expect(at("ai-days").css("thead th").map(&:text)).to eq([ "Day", "Estimated cost", "Paid calls", "From the cache" ])
      expect(page_text).to include("Estimated from the token counts and the price list. Answers from the cache cost nothing. Days in Europe/Berlin, as the budgets count.")
    end

    it "says no record for a day before the first recorded call, and draws no bar for it" do
      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 13, 10, 0))

      shown

      expect(table_rows.map { |row| row[1] }).to eq([ "0.0000 USD", "0.0000 USD", "0.0200 USD", "no record", "no record", "no record", "no record" ])
      days = page.css("svg .chart-day")
      expect(days.map { |day| day["aria-label"] }).to eq([
        "09 Dec 2026: no record", "10 Dec 2026: no record", "11 Dec 2026: no record", "12 Dec 2026: no record",
        "13 Dec 2026: 0.0200 USD, 1 paid call, 0 from the cache", "14 Dec 2026: 0.0000 USD, 0 paid calls, 0 from the cache",
        "15 Dec 2026: 0.0000 USD, 0 paid calls, 0 from the cache"
      ])
      expect(days.map { |day| day.css(".chart-bar").size }).to eq([ 0, 0, 0, 0, 1, 0, 0 ])
      expect(days.map { |day| day.css(".chart-gap").size }).to eq([ 1, 1, 1, 1, 0, 0, 0 ])
    end

    # The first call ever at 23:30 UTC is a call of the next day in Berlin, where the budgets count. The day before,
    # which is its UTC day, has no record: it does not read as a day on which nothing was spent.
    it "says no record for the UTC day of a first call that was made on the next business day" do
      create(:ai_request, estimated_cost: "0.02", started_at: Time.utc(2026, 12, 13, 23, 30))

      shown

      expect(table_rows.first(3)).to eq([
        [ "15 Dec 2026", "0.0000 USD", "0", "0" ], [ "14 Dec 2026", "0.0200 USD", "1", "0" ], [ "13 Dec 2026", "no record", "—", "—" ]
      ])
      labels = page.css("svg .chart-day").map { |day| day["aria-label"] }
      expect(labels.last(3)).to eq([ "13 Dec 2026: no record", "14 Dec 2026: 0.0200 USD, 1 paid call, 0 from the cache", "15 Dec 2026: 0.0000 USD, 0 paid calls, 0 from the cache" ])
      expect(labels).not_to include("13 Dec 2026: 0.0000 USD, 0 paid calls, 0 from the cache")
    end

    it "draws the chart on the server: a bar per day with a cost, today's marked and named, each day with its sentence three times over" do
      history

      shown

      days = page.css("svg .chart-day")
      today = days.last
      expect(days.map { |day| day.at_css("text.chart-label")&.text }).to eq([ "09 Dec", "10 Dec", "11 Dec", "12 Dec", "13 Dec", "14 Dec", "Today" ])
      # Seven bands are wide enough: every label, today's too, stands under the middle of its band.
      expect(days.map { |day| [ day.at_css("text.chart-label")["x"], day.at_css("text.chart-label")["text-anchor"] ] }.uniq).to eq([ [ "50%", "middle" ] ])
      expect(days.map { |day| day["tabindex"] }).to eq(%w[-1 -1 -1 -1 -1 -1 0])
      days.each do |day|
        expect(day["role"]).to eq("img")
        expect(day.at_css("title").text).to eq(day["aria-label"]).and eq(day["data-chart-text"])
      end
      expect(today["aria-label"]).to eq("15 Dec 2026: 0.1412 USD, 2 paid calls, 1 from the cache")
      expect(today.at_css("rect.chart-bar")["class"].split).to eq(%w[chart-bar chart-bar-today])
      expect(today.at_css("text.chart-label")["class"].split).to include("chart-label-today")
      expect(page.css("svg rect.chart-bar-today").size).to eq(1)
      # Each bar carries its cost in two decimals, a day without a record none; the largest day leaves room for its figure.
      expect(days.map { |day| day.at_css(".chart-value")&.text }).to eq([ "0", "0", "0", "0", "0.86", "0", "0.14" ])
      expect(page.css("figure svg[aria-hidden='true'] text")).to be_empty
      expect(days[4].at_css("rect.chart-bar").to_h).to include("y" => "14.0", "height" => "150.0", "rx" => "4")
      expect(days[4].at_css(".chart-value")["y"].to_i).to eq(21)
      # Every second label is one a narrow chart leaves out (the stylesheet, by the chart's own width).
      expect(days.map { |day| day.at_css("text.chart-label")["class"].split.include?("chart-label-wide") }).to eq([ false, true, false, true, false, true, false ])
      expect(page.at_css("figure")["class"].split).to include("chart")
      expect(page.at_css("figure [data-chart-target='readout']").text).to eq(today["aria-label"])
      expect(page.at_css("figure")["data-controller"]).to eq("chart")
      expect(page.css("figure script, figure canvas, figure [style]")).to be_empty
    end

    it "answers the switch's request for the frame with the card alone" do
      history

      shown("/admin?days=30", headers: { "Turbo-Frame" => "ai-usage" })

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML5.fragment(response.body)
      expect(body.children.reject { |child| child.text? && child.text.strip.empty? }.map(&:name)).to eq([ "turbo-frame" ])
      expect(body.at_css("turbo-frame")["id"]).to eq("ai-usage")
      # What the frame's controller puts the focus on once the frame has rendered: the link chosen now.
      expect(body.css("[data-segmented-target='chosen']").map { |link| [ link.text, link["href"], link["aria-current"] ] }).to eq([ [ "30D", "/admin?days=30", "true" ] ])
      expect(body.css("h1, nav, aside, header, .stat")).to be_empty
      expect(body.css("#ai-days tbody tr").size).to eq(30)
      expect(body.at_css("#ai-today").text.squish).to eq("Today 0.1412 of 3.00 USD 2.8588 USD left")
      expect(response.body).not_to include("<html", "Waits for a person", "Latest products")
    end

    it "renders the whole page for another frame, and the frame is on the page for Turbo to find" do
      shown(headers: { "Turbo-Frame" => "something-else" })

      expect(page.css("h1").size).to eq(1)
      expect(page.at_css("turbo-frame#ai-usage section[aria-labelledby='ai']")).to be_present
    end
  end

  describe "Latest products" do
    it "shows the newest listings whose details were read, newest first, each with its picture, its state and the supplier's price" do
      pictured = create(:product, :published, supplier: fnc, original_title: "Pictured Statue", character: nil, studio: nil, published_at: 1.hour.ago,
                                              min_full_price: BigDecimal("609"), max_full_price: BigDecimal("689.5"),
                                              thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/320w/products/21577/1/front.jpg?c=2")
      bare = create(:product, :published, supplier: fnc, original_title: "Bare Statue", character: "Lantern Fox", studio: "Moth Lantern Studio", first_seen_at: now - 2.hours, published_at: 2.hours.ago)
      third = create(:product, :published, supplier: fnc, original_title: "Third Statue", published_at: 3.hours.ago, currency: "EUR")
      create(:prepared_product, supplier_product: third, state: "review")
      create(:product, supplier: fnc, original_title: "Delta Pending Import", first_seen_at: now, last_seen_at: now)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(section("latest-products").css("tbody tr").map { |row| row["id"] }).to eq([ pictured, bare, third ].map { |product| "latest-#{product.id}" })
      cells = ->(product) { row(product).css("td").to_h { |cell| [ cell["data-cell"], cell.text.squish ] } }
      expect(cells.call(pictured)).to include("product" => "Pictured Statue", "state" => "not prepared", "price" => "609.00 – 689.50 USD")
      # Named by the character where the supplier states one; the title is the link's own title, in full.
      expect(cells.call(bare)).to include("product" => "Lantern Fox Moth Lantern Studio", "seen" => "2026-11-20 16:00 UTC")
      expect(row(bare).at_css("a.line-clamp-2")["title"]).to eq("Bare Statue")
      expect(cells.call(third)).to include("state" => "review", "price" => "300.00 EUR")
      # The picture repeats the name's link: it is no second stop for the keyboard.
      expect(row(pictured).css("a").map { |link| [ link["href"], link["tabindex"], link["aria-hidden"] ] }).to eq([ [ "/admin/products/#{pictured.id}", "-1", "true" ], [ "/admin/products/#{pictured.id}", nil, nil ] ])
      expect_thumbnail(row(pictured), pictured.thumbnail_url)
      expect_placeholder(row(bare))
      expect(section("latest-products").text).not_to include("Delta Pending Import", "No products yet.")
      expect(section("latest-products").at_css("a[href='/admin/products']").text.squish).to eq("All products")
      # The supplier's own picture at its stored address: no copy, no proxy, and nothing fetched by the app.
      expect(page.css("main img").map { |image| image["src"] }.uniq).to eq([ pictured.thumbnail_url ])
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe "Latest products, prepared" do
    # Owner, decision AC (#77, PR 4): a prepared listing opens on its tab Prepared data, the others on Supplier data.
    it "links a prepared listing to the tab of its page that has its work" do
      prepared = create(:product, :published, supplier: fnc, original_title: "Prepared Statue", published_at: 1.hour.ago)
      create(:prepared_product, supplier_product: prepared)
      fresh = create(:product, :published, supplier: fnc, original_title: "Fresh Statue", published_at: 2.hours.ago)

      get "/admin"

      expect(section("latest-products").css("a.dash-name").map { |link| link["href"] })
        .to eq([ "/admin/products/#{prepared.id}/preparation", "/admin/products/#{fresh.id}" ])
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe "Recent syncs" do
    it "shows the three newest runs, each a link to its run with its start, its mode and its status as text" do
      run("succeeded", at: t0 - 1.day)
      partial = run("partial", mode: "refresh", at: t0 - 12.hours)
      failed = run("failed", at: t0 - 2.hours)
      running = run("running", mode: "retry", at: t0 + 5.hours)

      get "/admin"

      links = section("recent-syncs").css("ul > li > a")
      expect(links.map { |link| link["href"] }).to eq([ running, failed, partial ].map { |run| "/admin/sync_runs/#{run.id}" })
      expect(links.map { |link| link.text.squish }).to eq([
        "2026-11-20 17:00 UTC, Retry, running", "2026-11-20 10:00 UTC, Incremental, failed", "2026-11-20 00:00 UTC, Refresh, partial"
      ])
      expect(links.map { |link| link.at_css(".badge")["class"].split.last }).to eq(%w[badge-info badge-error badge-review])
      expect(links.map { |link| link.at_css("time")["datetime"] }).to eq([ "2026-11-20T17:00:00Z", "2026-11-20T10:00:00Z", "2026-11-20T00:00:00Z" ])
      expect(section("recent-syncs").css("div[aria-hidden='true'] span").map(&:text)).to eq([ "Started", "Mode", "Status", "" ])
      # The heading row and the three columns are a wide card's; a narrow one puts the mode under the start.
      expect(section("recent-syncs")["class"].split).to include("@container")
      expect(section("recent-syncs").at_css("div[aria-hidden='true']")["class"].split).to include("hidden", "@lg:grid")
      expect(section("recent-syncs").at_css("a[href='/admin/sync_runs']").text.squish).to eq("All runs")
      expect(text_of("last-failure")).to eq("Last failure: fnc · failed 2026-11-20 10:00 UTC")
      expect(at("last-failure").at_css("a[href='/admin/sync_runs/#{failed.id}']").text.squish).to eq("fnc · failed")
      expect(section("recent-syncs").css("table")).to be_empty
    end

    # A skipped run found another one working and did nothing: it is a run like the others in the list, in the
    # neutral tone and without an icon, and it is no failure.
    it "shows a skipped run among the three as skipped, in the neutral tone, without an icon, and not as a failure" do
      run("succeeded", at: t0 - 3.hours)
      skipped = run("skipped", mode: "refresh", at: t0 - 2.hours)
      run("partial", at: t0 - 1.hour)

      get "/admin"

      links = section("recent-syncs").css("ul > li > a")
      expect(links.map { |link| link.text.squish }).to eq([
        "2026-11-20 11:00 UTC, Incremental, partial", "2026-11-20 10:00 UTC, Refresh, skipped", "2026-11-20 09:00 UTC, Incremental, succeeded"
      ])
      row = links[1]
      expect(row["href"]).to eq("/admin/sync_runs/#{skipped.id}")
      expect(row.at_css(".badge")["class"].split).to eq(%w[badge badge-neutral])
      expect(row.at_css(".badge svg")).to be_nil
      expect(links.map { |link| link.at_css(".badge svg").present? }).to eq([ true, false, true ])
      expect(at("last-failure")).to be_nil
    end

    it "names the supplier beside the mode where there is more than one" do
      create(:supplier, slug: "second", name: "Second", last_successful_sync_at: now)
      run("succeeded")

      get "/admin"

      expect(section("recent-syncs").at_css("ul > li > a").text.squish).to eq("2026-11-20 17:40 UTC, Incremental fnc, succeeded")
    end

    it "names the last failure also where it is not among the three newest runs, and none where no run failed" do
      old = run("interrupted", at: t0 - 9.days)
      3.times { |index| run("succeeded", at: t0 - index.hours) }

      get "/admin"

      expect(section("recent-syncs").css("ul > li").size).to eq(3)
      expect(text_of("last-failure")).to eq("Last failure: fnc · interrupted 2026-11-11 12:00 UTC")
      expect(at("last-failure").at_css("a")["href"]).to eq("/admin/sync_runs/#{old.id}")

      old.destroy!
      get "/admin"
      expect(at("last-failure")).to be_nil
    end
  end

  it "shows at most three runs and five products" do
    create_list(:sync_run, 10, supplier: fnc, started_at: t0, finished_at: t0 + 1.minute)
    create_list(:product, 10, :published, supplier: fnc, published_at: t0, first_seen_at: t0, last_seen_at: t0)

    get "/admin"

    expect(response).to have_http_status(:ok)
    expect(section("recent-syncs").css("ul > li > a[href^='/admin/sync_runs/']").size).to eq(3)
    expect(section("latest-products").css("tbody tr").size).to eq(5)
  end

  describe "Supplier catalog" do
    def tiles = strip("supplier-catalog")

    it "summarises the catalogue in seven numbers, each linked to the list it counts" do
      pictured = create(:product, :published, supplier: fnc, first_seen_at: t0 - 3.days, published_at: t0 - 3.days)
      create(:product_variant, product: pictured, full_price: BigDecimal("609"))
      create(:product_image, product: pictured)
      create(:product, supplier: fnc, first_seen_at: now.beginning_of_day + 1.minute, last_seen_at: t0)
      create(:product, :failed, supplier: fnc, first_seen_at: t0 - 2.days, last_seen_at: t0, needs_review: true)
      create(:product, :published, supplier: fnc, original_title: "Bravo Naruto Figure", first_seen_at: t0 - 20.days, last_seen_at: t0, published_at: t0 - 20.days)
      run("failed", at: t0 - 2.hours)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(tiles).to eq(
        "Discovered products" => [ "4", "/admin/products", "2 with extracted details" ],
        "New in the last 7 days" => [ "3", "/admin/products?days=7", nil ],
        "Awaiting details" => [ "1", "/admin/products?status=pending", "1 failed" ],
        "Manual supplier checks" => [ "1", "/admin/products?flag=needs_review", nil ],
        "Missing images" => [ "1", "/admin/products?flag=missing_images", nil ],
        "Unknown full price" => [ "1", "/admin/products?flag=unknown_price", nil ],
        "Sync failures (7 days)" => [ "1", "/admin/sync_runs?status=failed", "failed, blocked or interrupted" ]
      )
      expect(text_of("new-today")).to eq("1 new today (UTC day)")
      tiles.except("Sync failures (7 days)").each { |label, (number, href, _)| expect(listed(href)).to eq(number.to_i), "#{label}: #{href} listed another number" }
    end

    # #114.
    it "does not count a listing as new that was old when the app first saw it, and its links list the same" do
      create(:product, supplier: fnc, first_seen_at: now - 1.minute, first_picture_at: now - 100.days)
      create(:product, supplier: fnc, first_seen_at: now - 1.minute, first_picture_at: now - 2.days)
      create(:product, supplier: fnc, first_seen_at: now - 1.minute, first_picture_at: now - 2.minutes)
      create(:product, supplier: fnc, first_seen_at: now - 1.minute)

      get "/admin"

      new_today, new_week = at("new-today"), tiles["New in the last 7 days"]
      expect(text_of("new-today")).to eq("2 new today (UTC day)")
      expect(new_week.first).to eq("3")
      expect(listed(new_today["href"])).to eq(2)
      expect(listed(new_week.second)).to eq(3)
    end

    it "does not count old failures or skipped runs as recent sync failures" do
      run("failed", at: t0 - 8.days)
      run("skipped", at: t0)
      run("blocked", at: t0)
      run("interrupted", at: t0)

      get "/admin"

      expect(tiles["Sync failures (7 days)"].first).to eq("2")
      expect(page_text).not_to include("synchronisation running")
    end
  end

  describe "Shop" do
    it "shows how many products are in the shop and how they stand, from the database, each number linked to the list it counts" do
      shop_in_every_state

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(at("status-when-read").at_css("time[datetime]")).to be_present
      numbers = strip("shop-numbers")
      expect(numbers.delete("Status when last read")).to match([ "2 active · 2 draft · 1 archived", nil, start_with("2 not read yet · oldest reading") ])
      expect(numbers).to eq(
        "In the shop" => [ "7", "/admin/imports?shop=yes", nil ],
        "Something open" => [ "3", "/admin/imports?shop=open", "by the latest push" ],
        "Created by the import" => [ "2", "/admin/imports?shop=created", nil ],
        "The shop had already" => [ "5", "/admin/imports?shop=existing", nil ],
        "Prepared" => [ "13", "/admin/imports", nil ],
        "Ready" => [ "5", "/admin/imports?state=ready", nil ],
        "Excluded" => [ "2", "/admin/imports?state=excluded", nil ],
        "Supplier listings" => [ "13", nil, "not delisted, excluded ones included" ]
      )
      # The same number, the same list: "Ready, not in the shop" is in the strip at the top alone.
      expect(text_of("ready-not-in-the-shop")).to eq("2 ready, not in the shop a dry run or a push comes next")
      expect(section("shop-numbers").at_css("#ready-not-in-the-shop")).to be_nil
      expect(section("shop-numbers").text.squish).to end_with("From the database: the links to the shop's products and what the pushes read, with its time. Nothing on this page asks the shop.")
      numbers.each { |label, (number, href, _)| expect(listed(href)).to eq(number.to_i), "#{label}: #{href} listed another number" if href }
      expect(listed("/admin/imports?shop=no&state=ready")).to eq(2)
      expect(a_request(:any, //)).not_to have_been_made
    end

    # #171: a number, a list, and the same words in both places.
    it "says how many products the shop no longer has, apart from those in the shop, each linked to the list it counts" do
      in_the_shop("ACTIVE")
      in_the_shop("ACTIVE").tap { |prepared| looked(prepared, :missing) }
      in_the_shop(:missing, state: "excluded")

      get "/admin"

      expect(strip("shop-numbers")["In the shop"].first(2)).to eq([ "1", "/admin/imports?shop=yes" ])
      note = section("shop-numbers").css("a").find { |link| link.text.include?("no longer in the shop") }
      expect([ note.text, note["href"] ]).to eq([ "1 no longer in the shop", "/admin/imports?shop=gone" ])
      expect(section("shop-numbers").text.squish).to include("1 active")
      expect(attention_rows).to include([ "No longer in the shop", 1, "/admin/imports?shop=gone" ])
      expect(attention_names("gone").size).to eq(1)
      expect(section("latest-products").css("td[data-cell='state']").map { |cell| cell.text.squish }.tally).to include("ready No longer in the shop" => 1, "ready In the shop" => 1)
      expect(listed("/admin/imports?shop=gone")).to eq(1)
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "shows nothing to count before anything is in the shop" do
      get "/admin"

      expect(strip("shop-numbers").except("Status when last read").values.map(&:first).uniq).to eq([ "0" ])
      expect(text_of("status-when-read")).to eq("Status when last read —")
    end
  end

  describe "Suppliers" do
    let!(:fnc) do
      create(
        :fnc_supplier,
        last_successful_sync_at: t0 - 1.day,
        last_sync_checkpoint: { "version" => 1, "completed_at" => "2026-11-19T12:04:00.000000Z", "newest_identity" => "21632", "boundary_identities" => %w[21632 21624] }
      )
    end
    let!(:retired) { create(:supplier, slug: "retired", name: "Retired Supplier", active: false) }

    def details(supplier) = at("supplier-#{supplier.slug}").at_css("details")
    def technical(supplier) = details(supplier).css("dt").map(&:text).zip(details(supplier).css("dd").map { |value| value.text.squish }).to_h

    it "shows the suppliers with their last successful synchronisation, and offers a sync only for active ones, as before" do
      get "/admin"

      expect(at("supplier-fnc").text.squish).to start_with("Fanatic Anime Store (fnc) active Last successful sync 2026-11-19 12:00 UTC Sync now Refresh existing Retry failed")
      expect(at("supplier-retired").text.squish).to start_with("Retired Supplier (retired) inactive Last successful sync never Technical details")
      sync_forms = page.css("form").map { |form| form["action"] }.grep(%r{\A/admin/sync_runs})
      expect(sync_forms).to eq(
        [ "/admin/sync_runs?mode=incremental&supplier=fnc", "/admin/sync_runs?mode=refresh&supplier=fnc", "/admin/sync_runs?mode=retry&supplier=fnc" ]
      )
      expect(at("supplier-fnc").css("form").map { |form| [ form["method"], form.at_css("button").text ] }).to eq(
        [ [ "post", "Sync now" ], [ "post", "Refresh existing" ], [ "post", "Retry failed" ] ]
      )
      expect(at("supplier-retired").css("form, button")).to be_empty
    end

    it "folds the checkpoint, the robots.txt policy and the request interval into technical details that are closed" do
      get "/admin"

      [ fnc, retired ].each do |supplier|
        expect(details(supplier)["open"]).to be_nil
        expect(details(supplier).at_css("summary").text.squish).to eq("Technical details")
      end
      expect(technical(fnc)).to eq("Checkpoint" => "newest 21632", "robots.txt policy" => "permission granted", "Request interval" => "10.0 s")
      expect(technical(retired)).to include("Checkpoint" => "none – run an initial sync", "robots.txt policy" => "enforce")
      # Outside the folded part a supplier's card says none of the three.
      visible = at("supplier-fnc").dup.tap { |card| card.at_css("details").remove }.text
      expect(visible).not_to include("Checkpoint", "robots.txt", "Request interval", "21632")
    end

    it "queues the run a button asks for, as before the redesign" do
      expect { post "/admin/sync_runs?mode=refresh&supplier=fnc" }.to have_enqueued_job

      expect(response).to redirect_to("/admin/sync_runs")
    end
  end

  describe "the page as a whole" do
    def writes_during
      writes = []
      counter = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      writes
    end

    def world
      fnc
      shop_in_every_state
      run("failed")
      run("running", mode: "refresh", at: now - 1.minute)
      create(:ai_request, estimated_cost: "0.0412", started_at: now - 2.hours)
      ImportRun.create!(stage: "drafts", status: "done", trigger: "scheduler", started_at: now - 30.minutes, finished_at: now - 20.minutes, batch_limit: 10)
      create(:product, :published, supplier: fnc, published_at: 1.hour.ago, thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/320w/products/1/1/front.jpg?c=2")
    end

    let(:released) do
      { "IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP,
        "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN,
        "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }
    end

    it "sends no request, queues no job and writes no row, whatever is released, for seven days and for thirty" do
      world
      clear_enqueued_jobs

      writes = writes_during do
        with_environment(released) do
          get "/admin"
          expect(response).to have_http_status(:ok)
          get "/admin?days=30"
          get "/admin", headers: { "Turbo-Frame" => "ai-usage" }
        end
      end

      expect(response).to have_http_status(:ok)
      expect(writes).to eq([])
      expect(a_request(:any, //)).not_to have_been_made
      expect(enqueued_jobs).to eq([])
    end

    it "has no style attribute, no inline style and no script of its own: the content security policy stays as it is" do
      world

      with_environment(released) { get "/admin?days=30" }

      expect(page.css("[style]")).to be_empty
      expect(page.css("main style, main script, main canvas, main iframe, main object, main embed")).to be_empty
      expect(page.css("main [onclick], main [onload], main [onmouseover], main [onfocus]")).to be_empty
      # Every address the page draws from is the app's own, but for a product picture at its supplier's.
      expect(page.css("main img").map { |image| URI(image["src"]).host }.uniq).to eq([ "cdn11.bigcommerce.com" ])
      expect(page.css("main svg image, main svg use, main svg foreignObject")).to be_empty
    end

    it "shows no personal value and no credential" do
      world
      personal = { "REPORT_TO" => "reports-owner@example.test", "MAIL_FROM" => "Feed Sender <sender-address@example.test>", "SCRAPER_CONTACT" => "contact-person@example.test" }
      personal.each { |key, value| save_setting(key, value) }

      with_environment(released) { get "/admin" }

      expect(response).to have_http_status(:ok)
      expect(FeedSettings.report_recipients).to eq([ "reports-owner@example.test" ])
      [ "reports-owner", "sender-address", "Feed Sender", "contact-person", ShopifyHelpers::TOKEN, AiHelpers::TEST_API_KEY, ShopifyHelpers::SHOP ].each do |value|
        expect(response.body).not_to include(value)
      end
    end

    it "reads with the same number of queries for six and for thirty products, runs, model calls and products whose stock is kept" do
      fnc
      fill = ->(count) do
        create_list(:product, count, :published, supplier: fnc, published_at: 1.hour.ago, thumbnail_url: "https://cdn11.bigcommerce.com/s-x/a.jpg")
        create_list(:sync_run, count, supplier: fnc, status: "failed", started_at: now - 30.minutes, finished_at: now - 29.minutes)
        count.times { |index| create(:ai_request, started_at: now - index.days) }
        count.times { |index| create(:prepared_product, state: %w[review failed ready][index % 3]) }
        create_list(:franchise, count, status: "proposed", origin: "model")
        # Products whose stock the app keeps, sold out at the supplier: the stock rule is asked about each of them.
        count.times do |index|
          prepared = stocked_product(skus: [ "stock-#{count}-#{index}" ], managed: true, now: now, listing: { supplier: fnc, availability: "out_of_stock" })
          started_with(prepared.shop_variants.sole, 2)
          shop_stated(prepared.shop_variants.sole, 1, at: now - 1.hour)
        end
      end

      fill.call(6)
      get "/admin"
      few = count_queries { get "/admin" }
      few_thirty = count_queries { get "/admin?days=30" }

      fill.call(24)

      expect(count_queries { get "/admin" }).to eq(few)
      expect(count_queries { get "/admin?days=30" }).to eq(few_thirty).and eq(few)
      expect(response).to have_http_status(:ok)
    end
  end
end
