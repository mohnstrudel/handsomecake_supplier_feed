require "rails_helper"

# The words of the dashboard (#77, PR 2; #111, step 2; docs/design/README.md,
# "The dashboard"): the rows of "Waits for a person" (owner, decision Q), the
# business day (decision J), the tile "Automation", what happens next to a
# stock the supplier no longer covers, and a budget's bar; and the mode pill
# (decisions H and M) and the entries (decision N) of Products' status
# line.
RSpec.describe Admin::DashboardHelper, type: :helper do
  let(:now) { Time.utc(2026, 12, 18, 11, 0) }

  around { |example| travel_to(now) { example.run } }

  def node(html) = Nokogiri::HTML5.fragment(html)
  def text(html) = node(html).text.squish

  describe "#mode_pill" do
    def mode(stage: "dry_run", unknown: nil, released: [], held: nil) = Imports::Automation::Mode.new(stage:, unknown:, released:, held:)

    # The table of the plan (#77, comment 7847795483, section 2.2).
    table = {
      "the stage is off" => [ { stage: "off" }, "Scheduled run off", "badge-neutral" ],
      "the setting is no stage of this version" => [ { stage: "off", unknown: "publish" }, "Scheduled run off", "badge-neutral" ],
      "the stage is off and the stock switch is on, without the shop's name" => [ { stage: "off", held: :shop_not_named }, "Scheduled run off", "badge-neutral" ],
      "dry_run, the stock not released" => [ { stage: "dry_run" }, "Preview only · No Shopify writes", "badge-info" ],
      "dry_run, nothing released, the shop not named" => [ { stage: "dry_run", held: :shop_not_named }, "Preview only · No Shopify writes", "badge-info" ],
      "dry_run, nothing released, stopped" => [ { stage: "dry_run", held: :stopped }, "Preview only · No Shopify writes", "badge-info" ],
      "it writes the stock" => [ { stage: "dry_run", released: %i[stock] }, "Dry runs · Keeps the stock", "badge-accent" ],
      "it writes drafts" => [ { stage: "drafts", released: %i[draft] }, "Creates drafts", "badge-accent" ],
      "it writes the stock and the prices" => [ { stage: "dry_run", released: %i[stock prices] }, "Dry runs · Keeps the stock · Writes prices and discounts", "badge-accent" ],
      "it writes drafts and the stock" => [ { stage: "drafts", released: %i[draft stock] }, "Creates drafts · Keeps the stock", "badge-accent" ],
      "it writes drafts and activations" => [ { stage: "activate", released: %i[draft activation] }, "Creates and activates drafts", "badge-accent" ],
      "it writes drafts, activations and the stock" => [ { stage: "activate", released: %i[draft stock activation] }, "Creates and activates drafts · Keeps the stock", "badge-accent" ],
      "something is released and the shop is not named" => [ { stage: "drafts", released: %i[draft], held: :shop_not_named },
                                                              "No Shopify writes · IMPORT_AUTOMATION_SHOP does not name the shop", "badge-review" ],
      "the stock alone is released and the shop is not named" => [ { stage: "dry_run", released: %i[stock], held: :shop_not_named },
                                                                    "No Shopify writes · IMPORT_AUTOMATION_SHOP does not name the shop", "badge-review" ],
      "something is released and an administrator stopped it" => [ { stage: "activate", released: %i[draft stock activation], held: :stopped },
                                                                    "No Shopify writes · stopped by an administrator", "badge-review" ]
    }

    table.each do |name, (attributes, words, tone)|
      it "says #{words.inspect} where #{name}" do
        pill = node(helper.mode_pill(mode(**attributes)))
        link = pill.at_css("a")

        expect(link["href"]).to eq("/admin/import_runs")
        expect(link.text).to eq(words)
        expect(link.at_css("span.badge")["class"].split).to contain_exactly("badge", tone)
        expect(link["title"]).to end_with("A person's confirmed push is not meant.")
      end
    end

    it "says Preview only in no case in which the scheduled run may write" do
      [ %i[draft], %i[stock], %i[draft stock], %i[draft activation], %i[draft stock activation] ].each do |released|
        expect(text(helper.mode_pill(mode(stage: "drafts", released: released)))).not_to include("Preview only", "No Shopify writes")
      end
    end

    it "names the stage in its title, and the stock where it is released" do
      expect(node(helper.mode_pill(mode(stage: "drafts", released: %i[draft]))).at_css("a")["title"])
        .to eq("The stage of the scheduled run is drafts (IMPORT_AUTOMATION). A person's confirmed push is not meant.")
      expect(node(helper.mode_pill(mode(stage: "dry_run", released: %i[stock]))).at_css("a")["title"])
        .to eq("The stage of the scheduled run is dry_run (IMPORT_AUTOMATION), and it keeps the stock (IMPORT_AUTOMATION_STOCK). A person's confirmed push is not meant.")
    end

    it "names a value that is no stage in its title, cut as the settings cut it and escaped" do
      value = %("><script>alert(1)</script>#{'x' * 60})
      html = with_environment("IMPORT_AUTOMATION" => value) { helper.mode_pill(Imports::Automation::Mode.current) }
      title = node(html).at_css("a")["title"]

      expect(html).not_to include("<script>")
      expect(node(html).css("script")).to be_empty
      expect(title).to start_with(%(IMPORT_AUTOMATION is ""><script>alert(1)</script>xxx)).and include("which is no stage of this version: the scheduled run is off.")
      expect(title[/is "(.*)", which/m, 1].length).to eq(40)
      expect(text(html)).to eq("Scheduled run off")
    end

    it "never prints the value of IMPORT_AUTOMATION_SHOP or the shop's domain, named or not" do
      [ ShopifyHelpers::SHOP, "another-shop.myshopify.com", nil ].each do |named|
        settings = { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_STOCK" => "true", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SHOP" => named }
        html = with_environment(settings) { helper.mode_pill(Imports::Automation::Mode.current) }

        expect(html).not_to include("myshopify", "test-shop", "another-shop")
        expect(text(html)).to eq(named == ShopifyHelpers::SHOP ? "Creates drafts · Keeps the stock" : "No Shopify writes · IMPORT_AUTOMATION_SHOP does not name the shop")
      end
    end

    it "words a kind of write it does not know yet by its key, rather than leave it out" do
      expect(text(helper.mode_pill(mode(stage: "activate", released: %i[draft price_rise])))).to eq("Creates drafts · Writes: price rise")
    end
  end

  describe "#status_entry" do
    def entry(state, at: now - 20.minutes, run: nil) = Admin::StatusLine::Entry.new(state: state, at: at, run: run)
    def html(name, entry) = node(helper.status_entry(name, entry))
    def sync_run(status) = create(:sync_run, supplier: create(:fnc_supplier), status: status, started_at: now - 20.minutes)
    def import_run(status) = ImportRun.create!(stage: "dry_run", status: status, trigger: "scheduler", started_at: now - 20.minutes, finished_at: now - 10.minutes, batch_limit: 10)

    it "tells the time of the last synchronisation with its date, in UTC for the browser to turn" do
      shown = html(:sync, entry("ok"))

      expect(shown.text.squish).to eq("Last sync 2026-12-18 10:40 UTC")
      expect(shown.at_css("time").to_h).to include("datetime" => "2026-12-18T10:40:00Z", "data-controller" => "local-time")
      expect(shown.css("a, .badge")).to be_empty
    end

    it "says of a partial synchronisation that it was partly successful, linked to the run" do
      run = sync_run("partial")
      shown = html(:sync, entry("partial", run: run))

      expect(shown.text.squish).to eq("Last sync 2026-12-18 10:40 UTC partly successful")
      expect(shown.at_css("a[href='/admin/sync_runs/#{run.id}'] .badge.badge-review").text).to eq("partly successful")
    end

    { "failed" => "latest run failed", "blocked" => "supplier refused", "interrupted" => "latest run interrupted" }.each do |status, words|
      it "says #{words.inspect} of a synchronisation that is #{status}, linked to the run" do
        run = sync_run(status)
        shown = html(:sync, entry("failed", run: run))

        expect(shown.text.squish).to eq("Last sync 2026-12-18 10:40 UTC #{words}")
        expect(shown.at_css("a[href='/admin/sync_runs/#{run.id}'] .badge.badge-error").text).to eq(words)
      end
    end

    it "says of an old synchronisation that it is out of date, and of none that there never was one" do
      expect(html(:sync, entry("stale", at: now - 5.hours)).text.squish).to eq("Last sync 2026-12-18 06:00 UTC out of date")
      expect(html(:sync, entry("stale")).at_css(".badge.badge-review").text).to eq("out of date")
      expect(helper.status_entry(:sync, entry("unknown", at: nil))).to eq("Last sync: never")
    end

    # That the scheduled run is off is the mode pill's to say, beside the entry: the line says it once.
    it "tells only the run while the scheduled run is off: its last run where one is recorded, and never that it is off" do
      expect(helper.status_entry(:run, entry("off", at: nil))).to eq("No run recorded")

      shown = html(:run, entry("off", run: import_run("failed")))

      expect(shown.text.squish).to eq("Last run 2026-12-18 10:40 UTC")
      expect(shown.at_css("a[href='/admin/import_runs'] time[datetime='2026-12-18T10:40:00Z']")).to be_present
      expect(shown.css(".badge")).to be_empty
      expect([ helper.status_entry(:run, entry("off", at: nil)), shown.text ].join).not_to match(/off/i)
    end

    it "tells the last scheduled run, linked to the runs" do
      shown = html(:run, entry("ok", run: import_run("done")))

      expect(shown.text.squish).to eq("Last run 2026-12-18 10:40 UTC")
      expect(shown.at_css("a[href='/admin/import_runs'] time[datetime='2026-12-18T10:40:00Z']")).to be_present
      expect(shown.css(".badge")).to be_empty
    end

    it "says of a scheduled run that it was partly done, failed, blocked or interrupted, or is out of date" do
      expect(html(:run, entry("partial", run: import_run("time_box"))).at_css(".badge.badge-review").text).to eq("partly done")
      %w[failed blocked interrupted].each do |status|
        shown = html(:run, entry("failed", run: import_run(status)))

        expect(shown.text.squish).to eq("Last run 2026-12-18 10:40 UTC #{status}")
        expect(shown.at_css(".badge.badge-error").text).to eq(status)
      end
      expect(html(:run, entry("stale")).at_css(".badge.badge-review").text).to eq("out of date")
      expect(helper.status_entry(:run, entry("unknown", at: nil))).to eq("No scheduled run recorded yet")
    end

    it "tells the last reading of the shop's stock, or that it is out of date, was never made, or that no shop is connected" do
      expect(html(:shop, entry("ok")).text.squish).to eq("Shop stock read 2026-12-18 10:40 UTC")
      expect(html(:shop, entry("ok")).css(".badge")).to be_empty
      expect(html(:shop, entry("stale", at: now - 3.days)).text.squish).to eq("Shop stock read 2026-12-15 11:00 UTC out of date")
      expect(html(:shop, entry("stale")).at_css(".badge.badge-review")).to be_present
      expect(helper.status_entry(:shop, entry("unknown", at: nil))).to eq("Shop stock: never read")
      expect(helper.status_entry(:shop, entry("off"))).to eq("Shop not connected")
    end

    it "knows its three entries and no other" do
      expect { helper.status_entry(:feed, entry("ok")) }.to raise_error(ArgumentError, /:feed/)
    end
  end

  describe "#attention_rows" do
    let(:catalog) { instance_double(Admin::CatalogNumbers, needs_review: 48, unknown_price: 1, missing_images: 2, failed: 3) }
    let(:shop) do
      instance_double(Admin::ShopNumbers, failed: 5, review: 33, successors_proposed: 4, franchises_to_confirm: 6, something_open: 7, gone: 10,
                                          side_waited_out: 8, main_franchise?: true, franchises?: true, franchises_not_sorted: 9)
    end

    it "gives the twelve rows in their order, each with its number, the list that shows it and names to be read" do
      rows = helper.attention_rows(catalog, shop)

      expect(rows.map { |row| [ row.label, row.number, row.path ] }).to eq([
        [ "Failed preparations", 5, "/admin/imports?state=failed" ],
        [ "Products to review", 33, "/admin/imports?state=review" ],
        [ "Side products that waited 14 days", 8, "/admin/imports?draft=side_waited_out" ],
        [ "Successor listings to decide", 4, "/admin/imports?successor=proposed" ],
        [ "Franchises to confirm", 6, "/admin/franchises" ],
        [ "Franchises not sorted", 9, "/admin/franchises#sorting" ],
        [ "No longer in the shop", 10, "/admin/imports?shop=gone" ],
        [ "In the shop, something open", 7, "/admin/imports?shop=open" ],
        [ "Manual supplier checks", 48, "/admin/products?flag=needs_review" ],
        [ "Missing full price", 1, "/admin/products?flag=unknown_price" ],
        [ "Missing images", 2, "/admin/products?flag=missing_images" ],
        [ "Details not read", 3, "/admin/products?status=failed" ]
      ])
      expect(rows.map(&:reason)).to eq(Admin::AttentionNames::LISTS.keys)
    end

    it "leaves a row with 0 out, and has no row where nothing needs attention" do
      allow(shop).to receive_messages(review: 0, franchises_to_confirm: 0, side_waited_out: 0, franchises_not_sorted: 0)
      allow(catalog).to receive_messages(missing_images: 0)

      expect(helper.attention_rows(catalog, shop).map(&:label)).to eq(
        [ "Failed preparations", "Successor listings to decide", "No longer in the shop", "In the shop, something open", "Manual supplier checks", "Missing full price", "Details not read" ]
      )

      nothing = helper.attention_rows(instance_double(Admin::CatalogNumbers, needs_review: 0, unknown_price: 0, missing_images: 0, failed: 0),
                                      instance_double(Admin::ShopNumbers, failed: 0, review: 0, successors_proposed: 0, franchises_to_confirm: 0, something_open: 0, gone: 0,
                                                                          side_waited_out: 0, main_franchise?: true, franchises_not_sorted: 0))
      expect(nothing).to eq([])
    end

    it "names the days of the rule (Spacing::WAIT_LIMIT), not days of its own" do
      # Loaded before: its LABELS keep the days they are read with, for every example after this one.
      Imports::Automation::DraftCheck
      stub_const("Imports::Automation::Spacing::WAIT_LIMIT", 10.days)
      expect(helper.attention_rows(catalog, shop).map(&:label)).to include("Side products that waited 10 days")
    end

    # Main or side (#121): while no franchise is main, the scheduled run keeps no distance, and "not sorted" is a number that means nothing.
    describe "while no franchise is sorted as main" do
      before { allow(shop).to receive_messages(main_franchise?: false) }

      it "has no row for the franchises not sorted, and does not ask for their number for a row" do
        expect(helper.attention_rows(catalog, shop).map(&:label)).not_to include("Franchises not sorted")
        expect(helper.sorting_in_use?(shop)).to be(false)
      end

      it "keeps the row of the side products that waited: they are a person's whatever the rule does now" do
        expect(helper.attention_rows(catalog, shop).map(&:label)).to include("Side products that waited 14 days")
      end

      it "says so in a sentence while there are franchises, sorted or not, and not where there are none or one is main" do
        expect(helper.sorting_idle?(shop)).to be(true)
        # Every franchise is sorted as side, or gets its sorting with "Confirm": still no distance.
        allow(shop).to receive_messages(franchises_not_sorted: 0)
        expect(helper.sorting_idle?(shop)).to be(true)
        allow(shop).to receive_messages(franchises?: false)
        expect(helper.sorting_idle?(shop)).to be(false)
        allow(shop).to receive_messages(franchises?: true, main_franchise?: true)
        expect(helper.sorting_idle?(shop)).to be(false)
      end
    end
  end

  describe "#attention_name" do
    it "names a product by its character, else its title, else its key, a listing by its title and a franchise by its name, each a link to its page" do
      prepared = create(:prepared_product, supplier_product: create(:product), character: "Tide Warden", title: "Saga - Tide Warden | by A Studio")
      page = "/admin/products/#{prepared.supplier_product.id}/preparation"
      listing = create(:product, original_title: "【PRE-ORDER】Ember Knight")
      franchise = create(:franchise, name: "Saga")

      expect(node(helper.attention_name(prepared)).at_css("a").to_h).to eq("class" => "names-link", "href" => page)
      expect(text(helper.attention_name(prepared))).to eq("Tide Warden")
      prepared.character = nil
      expect(text(helper.attention_name(prepared))).to eq("Saga - Tide Warden | by A Studio")
      prepared.title = nil
      expect(helper.prepared_name(prepared)).to eq(prepared.import_key)
      expect(node(helper.attention_name(listing)).at_css("a").to_h).to include("href" => "/admin/products/#{listing.id}", "title" => "【PRE-ORDER】Ember Knight")
      expect(text(helper.attention_name(listing))).to eq("Ember Knight")
      expect(node(helper.attention_name(franchise)).at_css("a")["href"]).to eq("/admin/franchises#franchise-#{franchise.id}")
    end
  end

  describe "#next_for_stock" do
    def mode(*releases, held: nil) = Imports::Automation::Mode.new(stage: "dry_run", unknown: nil, released: releases, held: held)
    def numbers(ended = false) = instance_double(Admin::AutomationNumbers, stock_ended?: ended)
    def said(mode, ended: false, turn: :next, refusal: nil)
      check = instance_double(Imports::Automation::MaintenanceCheck, to_zero_refusal: refusal, to_zero_turn: turn)
      helper.next_for_stock(check, :prepared, :entry, mode, numbers(ended))
    end

    it "gives the reason it waits in the check's words, before anything else" do
      expect(said(mode(:stock), refusal: Imports::Automation::MaintenanceCheck::Refusal.new(code: "person_at", detail: "Paused by a person."))).to eq("Paused by a person.")
    end

    it "says what the scheduled run does and when, as the check says its turn" do
      expect(said(mode(:stock))).to eq("The next scheduled run sets it to 0.")
      expect(said(mode(:stock), turn: :coming)).to eq("A coming scheduled run sets it to 0 (at most 10 products a run).")
      with_environment("IMPORT_AUTOMATION_STOCK_PER_RUN" => "1") { expect(said(mode(:stock), turn: :coming)).to eq("A coming scheduled run sets it to 0 (at most 1 product a run).") }
      expect(said(mode(:stock), turn: :tomorrow)).to eq("Today's limit of stock writes is used up. A scheduled run sets it to 0 from tomorrow on.")
      expect(said(mode(:stock), ended: true)).to end_with("goes on tomorrow.")
    end

    it "says what a person presses where the scheduled run writes no stock now" do
      [ mode, mode(:draft), mode(:stock, held: :stopped) ].each do |silent|
        expect(said(silent)).to eq('Press "Check stock and prices (dry run)" on its page.')
      end
    end
  end

  # What came of the last scheduled run, from every count it keeps: what went wrong or waits is said, and never with a check.
  describe "a scheduled run's counts" do
    def run(status = "done", **counts) = ImportRun.new(stage: "dry_run", status: status, started_at: now - 20.minutes, counts: ImportRun::COUNTS.index_with(0).merge(counts.stringify_keys))
    def feed(run, state = "ok") = helper.feeds(status(run, state)).second
    def status(run, state)
      ok = ->(at_run = nil) { Admin::StatusLine::Entry.new(state: "ok", at: now, run: at_run) }
      instance_double(Admin::StatusLine, sync: ok.call, run: Admin::StatusLine::Entry.new(state: state, at: now, run: run), shop: ok.call)
    end
    def parts(run, state = "ok") = feed(run, state).parts.map { |part| [ part.words, part.tone ] }

    it "words every count there is, but for four that say how much work another one was" do
      expect(described_class::RUN_COUNTS.keys).to match_array(ImportRun::COUNTS)
      expect(described_class::RUN_COUNTS.select { |_, (kind, *)| kind == :silent }.keys).to eq(%w[steps_run ai_requests listings_read places_read])
      expect(described_class::RUN_COUNTS.values.map(&:first).uniq - described_class::RUN_KINDS.keys).to contain_exactly(:done, :wrong, :silent)
    end

    # By their names: a new column that fails, breaks off, is blocked, waits or is left has to be on the right side.
    ImportRun::COUNTS.each do |name|
      kind = case name
      when /_(failed|incomplete)\z/ then [ :bad, "dash-warn" ]
      when /_(blocked|waiting|left|spaced)\z/ then [ :warn, "dash-review" ]
      when "steps_run", "ai_requests", "listings_read", "places_read" then next
      else [ :good, "dash-ok" ]
      end

      it "says #{name}, #{kind.first == :good ? "with a check" : "in #{kind.first == :bad ? "red" : "amber"} with the triangle and without a check, also beside what went well"}" do
        shown = parts(run(name => 3)).sole
        expect(shown.first).to match(/\b3\b/)
        expect(shown.second).to eq(kind.first)
        beside = feed(run(name => 3, "listings_new" => 5))
        html = helper.safe_join(beside.parts.map { |part| helper.feed_part(part) })
        expect(node(html).at_css(".#{kind.second} svg").to_html).to include(node(helper.icon(kind.first == :good ? "check" : "triangle-exclamation-point")).at_css("path")["d"])
        next if kind.first == :good

        expect(beside.tone).to eq(kind.first)
        expect(node(html).css(".dash-ok")).to be_empty
        expect(beside.words).to include("5 prepared")
      end
    end

    it "puts what went wrong first, then what is blocked, waits or was left, and adds up what says the same" do
      expect(parts(run(listings_new: 2, products_again: 1, dry_runs_create: 4, dry_runs_nothing: 1, stock_written: 1, stock_incomplete: 1, stock_failed: 2, dry_runs_blocked: 1, listings_waiting: 12, drafts_spaced: 1, stock_left: 1))).to eq([
        [ "2 stock writes failed, 1 stock write did not end as planned", :bad ], [ "Blocked: 1 dry run", :warn ],
        [ "Waiting: 12 new listings, 1 side product until its turn", :warn ], [ "Left for now: 1 stock", :warn ], [ "3 prepared, 5 dry runs, 1 stock write", nil ]
      ])
    end

    it "says that nothing was due only of a run that counted nothing and ended well" do
      expect(parts(run)).to eq([ [ "nothing was due", :good ] ])
      expect(parts(run(dry_runs_create: 2))).to eq([ [ "2 dry runs", :good ] ])
      expect(parts(run("time_box"), "partial")).to eq([ [ "ran out of time", :warn ] ])
      expect(parts(run("running"))).to eq([ [ "running now", nil ] ])
      expect(parts(run("blocked", stock_failed: 1), "failed")).to eq([ [ "blocked", :bad ], [ "1 stock write failed", :bad ] ])
      expect(parts(run(stock_waiting: 2), "stale")).to eq([ [ "out of date", :warn ], [ "Waiting: 2 stocks", :warn ] ])
      # Off: told, and no alarm; and no check either.
      expect(parts(run(stock_failed: 1, stock_written: 1), "off")).to eq([ [ "1 stock write failed", nil ], [ "1 stock write", nil ] ])
    end

    describe "the line over them" do
      def verdict(run, state = "ok") = helper.overall_verdict(helper.feeds(status(run, state))).then { |part| [ part.words, part.tone ] }

      it "is that everything is up to date, also where a run left something for the next one" do
        expect(verdict(run)).to eq([ "Everything up to date.", :good ])
        expect(verdict(run(listings_waiting: 3))).to eq([ "Everything up to date.", :good ])
        expect(verdict(run("failed"), "off")).to eq([ "Everything up to date.", :good ])
      end

      it "names what is not, and is no check then" do
        expect(verdict(run(stock_incomplete: 1))).to eq([ "Something went wrong in the last scheduled run.", :bad ])
        expect(verdict(run("time_box"), "partial")).to eq([ "The last scheduled run ran out of time.", :warn ])
        expect(verdict(run("interrupted"), "failed")).to eq([ "The last scheduled run was interrupted.", :bad ])
        expect(verdict(run, "stale")).to eq([ "The scheduled run is out of date.", :warn ])
        expect(verdict(nil, "unknown")).to eq([ "The scheduled run never ran.", :warn ])
      end
    end
  end

  describe "#cost_figure" do
    it "has two decimals, and says of less than a cent that it is less" do
      expect(%w[0 0.001 0.01 0.1412 12.345].map { |cost| helper.cost_figure(BigDecimal(cost)) }).to eq(%w[0.00 <0.01 0.01 0.14 12.35])
    end
  end

  describe "#mode_sentence" do
    it "words a kind of write it does not know yet by its key, rather than leave it out" do
      mode = Imports::Automation::Mode.new(stage: "activate", unknown: nil, released: %i[draft price_rise], held: nil)
      expect(text(helper.mode_sentence(mode))).to eq("The scheduled run creates drafts and writes: price rise.")
    end
  end

  describe "#business_day_note" do
    it "says the business day, which is the next day from 23:00 UTC in winter, with the zone in its title and nothing for the browser to shift" do
      note = node(helper.business_day_note(Time.utc(2026, 12, 18, 23, 30))).at_css("span")

      expect(note.text).to eq("Business day 19 Dec 2026")
      expect(note.at_css("time").to_h).to eq("datetime" => "2026-12-19")
      expect(note["title"]).to eq("Counted in Europe/Berlin")
      expect(text(helper.business_day_note(Time.utc(2026, 12, 18, 22, 59)))).to eq("Business day 18 Dec 2026")
    end

    # local_time_controller.js writes the day of a time as "03 Dec 2026, 19:47" (en-GB, two digits): the day under the
    # title reads the same (spec/javascript/local_time_controller_source_spec.rb has the controller's side).
    it "writes the day as the times on the page are written: two digits, the month's short name, the year" do
      expect(text(helper.business_day_note(Time.utc(2026, 12, 3, 18, 47)))).to end_with(" 03 Dec 2026")
      expect(text(helper.business_day_note(Time.utc(2026, 5, 9, 12, 0)))).to end_with(" 09 May 2026")
    end

    it "follows BUSINESS_TIME_ZONE" do
      note = with_environment("BUSINESS_TIME_ZONE" => "America/New_York") { node(helper.business_day_note(Time.utc(2026, 12, 19, 3, 0))).at_css("span") }

      expect(note.text).to eq("Business day 18 Dec 2026")
      expect(note["title"]).to eq("Counted in America/New_York")
    end
  end

  describe "#budget_state" do
    def state(spent, limit) = helper.budget_state(BigDecimal(spent), BigDecimal(limit))

    it "is open below the limit, used up from the limit on, and none for a limit of 0, whatever was spent" do
      expect(state("2.9999", "3")).to eq(:open)
      expect(state("3", "3")).to eq(:used_up)
      expect(state("3.5", "3")).to eq(:used_up)
      expect(state("0", "0")).to eq(:none)
      expect(state("1.5", "0")).to eq(:none)
      expect(helper.budget_state(0, BigDecimal("3"))).to eq(:open)
      expect { helper.budget_state(0.5, BigDecimal("3")) }.to raise_error(ArgumentError, /never a Float/)
    end
  end

  # One wording of a limit of 0 for the dashboard's card and Products' line: "no budget", which is not a budget
  # that is used up. spec/requests/admin/dashboard_spec.rb and imports_spec.rb show it on the two pages.
  describe "#budget_stop" do
    def stop(day, month) = helper.budget_stop(day: { spent: BigDecimal(day[0]), limit: BigDecimal(day[1]) }, month: { spent: BigDecimal(month[0]), limit: BigDecimal(month[1]) })

    it "is nothing while both budgets have room" do
      expect(stop(%w[2.9999 3], %w[29 30])).to be_nil
      expect(helper.budget_stop(day: { spent: 0, limit: BigDecimal("3") }, month: { spent: 0, limit: BigDecimal("30") })).to be_nil
    end

    it "names the budget that is used up with its limit, the day's before the month's" do
      expect(stop(%w[3 3], %w[3 30])).to eq("The daily model budget is used up (3.00 USD).")
      expect(stop(%w[3 3.01], %w[3 3])).to eq("The monthly model budget is used up (3.00 USD).")
      expect(stop(%w[3 3], %w[30 30])).to eq("The daily model budget is used up (3.00 USD).")
    end

    it "says of a limit of 0 that there is no budget, in the dashboard's words, and never that 0.00 USD are used up" do
      expect(Admin::DashboardHelper::NO_BUDGET).to eq("no budget")
      expect(stop(%w[0 0], %w[0 30])).to eq("Model work has no budget: the daily model budget is 0.")
      expect(stop(%w[1 3], %w[1 0])).to eq("Model work has no budget: the monthly model budget is 0.")
      expect(stop(%w[0.5 0], %w[0.5 0])).to eq("Model work has no budget: the daily model budget is 0.")
      expect([ stop(%w[0 0], %w[0 30]), stop(%w[1 3], %w[1 0]) ].join).not_to match(/used up|0\.00 USD/)
    end
  end

  describe "#budget_meter" do
    def meter(spent, limit) = helper.budget_meter(BigDecimal(spent), BigDecimal(limit))

    it "gives what is left and the bar's value and max as decimal strings" do
      expect(meter("0.1412", "3")).to eq(left: BigDecimal("2.8588"), used_up: false, none: false, max: "3.0", value: "0.1412")
    end

    it "is used up from the limit on, never shows more than the limit and never less than nothing left" do
      expect(meter("3", "3")).to include(left: BigDecimal("0"), used_up: true, value: "3.0", max: "3.0")
      expect(meter("3.5", "3")).to include(left: BigDecimal("0"), used_up: true, value: "3.0", max: "3.0")
    end

    it "takes the Integer 0 a sum over no row is, and refuses a Float" do
      expect(helper.budget_meter(0, BigDecimal("3"))).to eq(left: BigDecimal("3"), used_up: false, none: false, max: "3.0", value: "0.0")
      expect { helper.budget_meter(0.1412, BigDecimal("3")) }.to raise_error(ArgumentError, /never a Float/)
      expect { helper.budget_meter(BigDecimal("1"), 3.0) }.to raise_error(ArgumentError, /never a Float/)
    end

    it "shows a full bar where there is no budget: a progress element needs a max above 0" do
      expect(meter("0", "0")).to include(none: true, used_up: true, value: "1.0", max: "1.0")
    end
  end
end
