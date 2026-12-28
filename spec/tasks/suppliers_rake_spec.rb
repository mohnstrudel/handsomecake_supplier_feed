require "rails_helper"
require "rake"

RSpec.describe "rake suppliers:*" do
  let!(:supplier) { create(:fnc_supplier) }

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before do
    Rake::Task.tasks.each(&:reenable)
    stub_fnc_robots
    stub_fnc_catalog_pages([ %w[messmer yagami] ])
    stub_fnc_product("messmer")
    stub_fnc_product("yagami")
    # The pictures of the cards, which suppliers:sync reads last (#165).
    stub_request(:get, %r{\Ahttps://cdn11\.bigcommerce\.com/}).to_return(status: 404)
  end

  def invoke(task, *arguments, env: {})
    output = StringIO.new
    original_stdout = $stdout
    original_env = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].reenable
    Rake::Task[task].invoke(*arguments)
    output.string
  ensure
    $stdout = original_stdout
    original_env&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  it "suppliers:sync synchronises every active supplier" do
    output = invoke("suppliers:sync")

    expect(output).to match(/fnc\s+initial\s+succeeded\s+pages=1 discovered=2 created=2/)
    expect(supplier.sync_runs.sole).to have_attributes(trigger: "cli", status: "succeeded")
  end

  it "suppliers:sync[fnc] synchronises one supplier and reports scheduler runs as such" do
    invoke("suppliers:sync", "fnc", env: { "DYNO" => "scheduler.1234" })

    expect(supplier.sync_runs.sole.trigger).to eq("scheduler")
  end

  it "suppliers:sync aborts for an unknown supplier" do
    expect { invoke("suppliers:sync", "nope") }.to raise_error(SystemExit).and output(/No active supplier/).to_stderr
  end

  it "suppliers:sync exits non-zero when the run fails, so the scheduler log shows it" do
    stub_request(:get, fnc_catalog_url(1)).to_return(status: 403, body: "Forbidden")

    expect { invoke("suppliers:sync") }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    expect(supplier.sync_runs.sole.status).to eq("blocked")
  end

  it "suppliers:initial_sync requires an explicit boundary" do
    expect { invoke("suppliers:initial_sync", "fnc") }.to raise_error(SystemExit).and output(/PAGES=.*UNTIL=/).to_stderr
    expect(SyncRun.count).to eq(0)
  end

  it "suppliers:initial_sync scans the requested number of pages" do
    invoke("suppliers:initial_sync", "fnc", env: { "PAGES" => "1", "DETAIL_LIMIT" => "1" })

    expect(supplier.sync_runs.sole).to have_attributes(mode: "initial", pages_scanned: 1, products_created: 1, products_deferred: 1)
    expect(supplier.sync_runs.sole.options).to include("pages" => 1, "detail_limit" => 1)
  end

  it "suppliers:refresh_existing and suppliers:retry_failed run their modes" do
    invoke("suppliers:sync")
    invoke("suppliers:refresh_existing")
    invoke("suppliers:retry_failed", "fnc")

    expect(supplier.sync_runs.order(:id).pluck(:mode)).to eq(%w[initial refresh retry])
  end

  it "suppliers:import imports one product by URL" do
    output = invoke("suppliers:import", fnc_url("messmer"))

    expect(output).to match(/created: #\d+ 【PRE-ORDER】Singularity Studio Messmer with LED \(status complete\)/)
    expect(supplier.products.sole.min_full_price).to eq(BigDecimal("609"))
  end

  it "suppliers:import refuses URLs outside the supported suppliers" do
    expect { invoke("suppliers:import", "https://example.com/x/") }.to raise_error(SystemExit).and output(/Import refused/).to_stderr
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end

  # #114.
  it "suppliers:picture_dates dates the stored listings from their addresses, prints counts, and asks the supplier nothing" do
    invoke("suppliers:sync")
    create(:product, supplier: supplier, external_id: "1", source_url: "https://www.fanaticanimestore.com/without-a-picture/")
    Product.update_all(first_picture_at: nil, first_seen_at: Time.utc(2026, 12, 3))
    published = Product.published.order(:id).pluck(:published_at)
    WebMock.reset!

    output = invoke("suppliers:picture_dates")

    expect(output).to eq("Listings: 3. With the date of their first picture: 2 (2 written now), without one: 1.\nOlder at the supplier when the app first saw them: 0.\n")
    expect(invoke("suppliers:picture_dates")).to include("2 (0 written now)")
    expect(Product.published.order(:id).pluck(:published_at)).to eq(published)
    expect(SyncRun.count).to eq(1)
  end

  # #114, part 2: the walk of the whole catalogue. The task opens, stops and
  # resumes it and says where it stands; only suppliers:sync reads it on.
  describe "suppliers:catalogue" do
    # Minute 0: a slice may read. The spec's time stands still, so a slice
    # reads to the end of the stand-in catalogue.
    around { |example| travel_to(Time.utc(2026, 12, 23, 10, 0)) { example.run } }

    def no_request = expect(a_request(:any, /.*/)).not_to have_been_made

    it "says that there is no walk yet, and asks the supplier nothing" do
      expect(invoke("suppliers:catalogue")).to eq(
        "fnc: no walk of the catalogue yet. START=yes BY=<who> (on Heroku: heroku run -e 'START=yes;BY=<who>' -- bin/rails \"suppliers:catalogue[fnc]\") opens one.\n"
      )
      expect(CatalogWalk.count).to eq(0)
      no_request
    end

    it "opens a walk with START=yes and BY, reads nothing itself and says who reads it on" do
      output = invoke("suppliers:catalogue", "fnc", env: { "START" => "yes", "BY" => "owner" })

      expect(CatalogWalk.sole).to have_attributes(status: "open", started_by: "owner", pages_read: 0, supplier_id: supplier.id)
      expect(output).to include("fnc: walk ##{CatalogWalk.sole.id} open, started 2026-12-23T10:00:00Z at #{fnc_catalog_url(1)}", "pages read: 0 in 0 slices",
                                "The hourly suppliers:sync reads it on after its own run: up to 10 minutes, never past minute 25.",
                                "\"Not on the catalogue\" cannot be said: not two complete walks of the last 30 days that began at the same address, " \
                                "were told how many listings there are and kept every card.\n")
      expect(output).not_to include("owner")
      no_request
      expect([ SyncRun.count, Product.count, CatalogCard.count ]).to eq([ 0, 0, 0 ])
    end

    it "refuses a start without BY, a second start, and a word that is not yes" do
      expect { invoke("suppliers:catalogue", env: { "START" => "yes" }) }.to raise_error(SystemExit).and output(/Refused: Say who starts the walk/).to_stderr
      expect { invoke("suppliers:catalogue", env: { "START" => "1", "BY" => "owner" }) }.to raise_error(SystemExit).and output(/START=yes is the word/).to_stderr
      expect(CatalogWalk.count).to eq(0)

      invoke("suppliers:catalogue", env: { "START" => "yes", "BY" => "owner" })
      expect { invoke("suppliers:catalogue", env: { "START" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/Refused: A walk of fnc is unfinished already \(open\)/).to_stderr
      expect(CatalogWalk.count).to eq(1)
    end

    it "refuses two words at once, and a word without a supplier where several are active" do
      expect { invoke("suppliers:catalogue", env: { "START" => "yes", "STOP" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/one of START=yes, STOP=yes and RESUME=yes/).to_stderr

      create(:supplier, slug: "second")
      expect { invoke("suppliers:catalogue", env: { "START" => "yes", "BY" => "owner" }) }.to raise_error(SystemExit).and output(/Name the supplier/).to_stderr
      expect(CatalogWalk.count).to eq(0)
    end

    it "stops a walk with STOP=yes and BY, and refuses where none is unfinished" do
      expect { invoke("suppliers:catalogue", env: { "STOP" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/Refused: No walk of fnc is unfinished/).to_stderr

      walk = create(:catalog_walk, supplier: supplier)
      expect { invoke("suppliers:catalogue", env: { "STOP" => "yes" }) }.to raise_error(SystemExit).and output(/Refused: Say who stops the walk/).to_stderr
      output = invoke("suppliers:catalogue", env: { "STOP" => "yes", "BY" => "owner" })

      expect(walk.reload).to have_attributes(status: "stopped", stopped_by: "owner")
      expect(output).to include("stopped", "Stopped 2026-12-23T10:00:00Z.")
      no_request
    end

    it "resumes a blocked walk with RESUME=yes and BY, and no other" do
      walk = create(:catalog_walk, supplier: supplier)
      expect { invoke("suppliers:catalogue", env: { "RESUME" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/Refused: The walk is open: only a blocked walk is resumed/).to_stderr

      walk.block!("Http::BlockedError")
      expect(invoke("suppliers:catalogue")).to include(
        "blocked", "last error: Http::BlockedError",
        "nothing is read until RESUME=yes BY=<who> (on Heroku: heroku run -e 'RESUME=yes;BY=<who>' -- bin/rails \"suppliers:catalogue[fnc]\"), once the reason is known."
      )
      output = invoke("suppliers:catalogue", env: { "RESUME" => "yes", "BY" => "owner" })

      expect(walk.reload).to have_attributes(status: "open", resumed_by: "owner")
      expect(output).to include("walk ##{walk.id} open")
      no_request
    end

    it "says of a complete walk what it counted, and when \"not on the catalogue\" can be said" do
      create(:catalog_walk, :complete, supplier: supplier, started_at: 9.days.ago, completed_at: 8.days.ago)
      create(:catalog_walk, :complete, supplier: supplier, started_at: 30.hours.ago, completed_at: 1.day.ago,
                                       pages_read: 289, slices: 6, cards_seen: 5767, stated_total: 5767, lowest_id: 1200, known_not_seen: 3, dates_out_of_order: 41)
      output = invoke("suppliers:catalogue", "fnc")

      expect(output).to include("complete", "pages read: 289 in 6 slices", "cards: 5767 of 5767 the catalogue states, lowest ID 1200\n",
                                "Known listings read lately that it did not see: 3. Cards dated later than a card with a higher ID: 41.",
                                "\"Not on the catalogue\" can be said: two complete walks of the last 30 days that began at the same address, " \
                                "were told how many listings there are and kept every card; and only of a listing known before the older of them began.\n")
      expect(output).not_to include("It cannot bear")
      no_request
    end

    it "says of a complete walk that read a card it could not keep, or was told no total, that it cannot bear \"not on the catalogue\"" do
      create(:catalog_walk, :complete, supplier: supplier, started_at: 9.days.ago, completed_at: 8.days.ago)
      lossy = create(:catalog_walk, :complete, supplier: supplier, started_at: 30.hours.ago, completed_at: 1.day.ago, cards_not_kept: 2)

      output = invoke("suppliers:catalogue", "fnc")
      expect(output).to include("lowest ID -, not kept (no ID could be read) 2\n", "It cannot bear \"not on the catalogue\": it read cards it could not keep.",
                                "\"Not on the catalogue\" cannot be said")

      lossy.update!(cards_not_kept: 0, stated_total: nil)
      expect(invoke("suppliers:catalogue", "fnc")).to include("It cannot bear \"not on the catalogue\": no page said how many listings the catalogue has.")
    end

    it "stops the walk of a supplier that is no longer active, and names it without being asked; it opens and resumes none" do
      walk = create(:catalog_walk, :blocked, supplier: supplier)
      supplier.update!(active: false)
      create(:supplier, slug: "second")

      expect(invoke("suppliers:catalogue")).to include("fnc: walk ##{walk.id} blocked", "second: no walk of the catalogue yet.")
      expect { invoke("suppliers:catalogue", "fnc", env: { "RESUME" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/Refused: fnc is not an active supplier/).to_stderr
      expect { invoke("suppliers:catalogue", "fnc", env: { "START" => "yes", "BY" => "owner" }) }
        .to raise_error(SystemExit).and output(/Refused: fnc is not an active supplier/).to_stderr

      output = invoke("suppliers:catalogue", "fnc", env: { "STOP" => "yes", "BY" => "owner" })
      expect(walk.reload).to have_attributes(status: "stopped", stopped_by: "owner")
      expect(output).to include("fnc: walk ##{walk.id} stopped")
      expect(invoke("suppliers:catalogue")).not_to include("fnc:")
      expect { invoke("suppliers:catalogue", "nobody") }.to raise_error(SystemExit).and output(/No supplier with slug "nobody" found/).to_stderr
      no_request
    end

    it "says of an open walk of a supplier that is not active that nothing reads it on" do
      create(:catalog_walk, supplier: supplier)
      supplier.update!(active: false)

      expect(invoke("suppliers:catalogue")).to include("fnc is not an active supplier: nothing reads it on. STOP=yes BY=<who>")
    end

    it "leaves the hour's synchronisation and its exit status as they were where the walk raises" do
      create(:catalog_walk, supplier: supplier)
      allow(Synchronization::CatalogueWalk).to receive(:after_sync).and_raise(ActiveRecord::ConnectionNotEstablished, "gone")

      output = nil
      expect { output = invoke("suppliers:sync") }.not_to raise_error

      expect(output).to match(/fnc\s+initial\s+succeeded/)
      expect(output).to match(/fnc\s+catalogue\s+! ActiveRecord::ConnectionNotEstablished: the walk was not read on\n/)
      expect(output).not_to include("gone")
    end

    it "is read on by suppliers:sync after the supplier's own run, which goes first" do
      invoke("suppliers:catalogue", env: { "START" => "yes", "BY" => "owner" })
      order = []
      allow(Synchronization::Runner).to receive(:new).and_wrap_original do |original, *arguments, **options|
        order << :sync
        original.call(*arguments, **options)
      end
      allow(Synchronization::CatalogueWalk).to receive(:after_sync).and_wrap_original do |original, *arguments, **options|
        order << :walk
        original.call(*arguments, **options)
      end

      output = invoke("suppliers:sync")

      expect(order).to eq(%i[sync walk])
      expect(output).to match(/fnc\s+initial\s+succeeded\s+pages=1 discovered=2 created=2/)
      expect(output).to match(/fnc\s+catalogue\s+complete\s+slice=complete pages=1 cards=2 read=1 seen=2\n/)
      expect(CatalogWalk.sole).to have_attributes(status: "complete", cards_seen: 2)
      expect(CatalogCard.order(:external_id).pluck(:external_id)).to eq(%w[21577 21615])
      expect(supplier.sync_runs.sole.status).to eq("succeeded")
    end

    # The listings behind the shop's older products (#51): the third and last thing of the entry.
    describe "the listings a person asked for on \"Take in for the stock\"" do
      before { StockTakeIn.create!(supplier: supplier, shopify_product_id: "gid://shopify/Product/1", product_title: "Made-up", card_external_id: "1", state: "asked", requested_by: "owner@example.com", requested_at: Time.current) }

      it "are read after the synchronisation and the slice, and no other entry reads them" do
        create(:catalog_walk, supplier: supplier)
        order = []
        allow(Synchronization::CatalogueWalk).to receive(:after_sync).and_wrap_original { |original, *arguments, **options| (order << :walk) && original.call(*arguments, **options) }
        allow(Synchronization::StockListings).to receive(:after_sync).and_wrap_original do |original, given, run, **options|
          order << [ :listings, run.status, options.fetch(:walk)&.outcome ]
          original.call(given, run, **options)
        end

        output = invoke("suppliers:sync")
        expect(order).to eq([ :walk, [ :listings, "succeeded", :complete ] ])
        expect(output).to match(/fnc\s+for the stock (nothing_to_read|too_late)\s+read=0 failed=0 refused=\d left=\d\n/)

        order.clear
        %w[suppliers:refresh_existing suppliers:retry_failed].each { |task| invoke(task) if Rake::Task.task_defined?(task) }
        expect(order).to be_empty
      end

      it "leave the hour's synchronisation and its exit status as they were where the reading raises" do
        allow(Synchronization::StockListings).to receive(:after_sync).and_raise(ActiveRecord::ConnectionNotEstablished, "gone")
        output = nil
        expect { output = invoke("suppliers:sync") }.not_to raise_error
        expect(output).to match(/fnc\s+for the stock ! ActiveRecord::ConnectionNotEstablished: no listing was read\n/)
        expect(output).not_to include("gone")
      end
    end

    # The cards' pictures (#165): the last thing of the entry.
    describe "the pictures of the catalogue's cards" do
      let(:portion) { Synchronization::CardPictures::Result.new(outcome: :read, read: 3, failed: 1, left: 7) }

      it "are read after everything else, and by no other entry" do
        create(:catalog_walk, supplier: supplier)
        order = []
        { Synchronization::CatalogueWalk => :walk, Synchronization::StockListings => :listings }.each do |reader, name|
          allow(reader).to receive(:after_sync).and_wrap_original { |original, *arguments, **options| (order << name) && original.call(*arguments, **options) }
        end
        allow(Synchronization::CardPictures).to receive(:after_sync) { |given, run, walk:| order << [ given.slug, run.status, walk&.outcome ] and portion }

        expect(invoke("suppliers:sync")).to match(/fnc\s+pictures\s+read\s+read=3 failed=1 left=7\n/)
        expect(order).to eq([ :walk, :listings, [ "fnc", "succeeded", :complete ] ])

        order.clear
        invoke("suppliers:initial_sync", "fnc", env: { "PAGES" => "1" })
        %w[suppliers:refresh_existing suppliers:retry_failed].each { |task| invoke(task) }
        expect(order).to be_empty
      end

      it "leave the hour's synchronisation and its exit status as they were where the reading raises or is refused" do
        allow(Synchronization::CardPictures).to receive(:after_sync).and_raise(ActiveRecord::ConnectionNotEstablished, "gone")
        output = nil
        expect { output = invoke("suppliers:sync") }.not_to raise_error
        expect(output).to match(/fnc\s+pictures\s+! ActiveRecord::ConnectionNotEstablished: the portion ended\n/)
        expect(output).not_to include("gone")

        allow(Synchronization::CardPictures).to receive(:after_sync).and_return(portion.with(outcome: :refused))
        expect { output = invoke("suppliers:sync") }.not_to raise_error
        expect(output).to match(/pictures\s+refused\s+read=3/)
      end
    end

    it "exits non-zero when the slice was refused, so that the scheduler log shows it" do
      create(:catalog_walk, supplier: supplier)
      page = { status: 200, body: fnc_catalog_html(%w[messmer yagami]), headers: { "Content-Type" => "text/html; charset=UTF-8" } }
      stub_request(:get, fnc_catalog_url(1)).to_return(page, { status: 403, body: "Forbidden" })

      expect { invoke("suppliers:sync") }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      expect(supplier.sync_runs.sole.status).to eq("succeeded")
      expect(CatalogWalk.sole).to be_blocked
    end

    it "is read on by no other task: not by an initial synchronisation, a refresh or a retry" do
      walk = create(:catalog_walk, supplier: supplier)

      invoke("suppliers:initial_sync", "fnc", env: { "PAGES" => "1" })
      invoke("suppliers:sync", "fnc", env: { "PAGES" => "1" })
      invoke("suppliers:refresh_existing")
      invoke("suppliers:retry_failed")

      expect(walk.reload).to have_attributes(status: "open", pages_read: 0, slices: 0)
      expect(CatalogCard.count).to eq(0)
    end

    it "reads no slice from suppliers:sync past minute 25" do
      walk = create(:catalog_walk, supplier: supplier)
      travel_to(Time.utc(2026, 12, 23, 10, 25))

      expect(invoke("suppliers:sync")).to match(/catalogue\s+open\s+slice=too_late pages=0/)
      expect(walk.reload.pages_read).to eq(0)
    end
  end

  it "suppliers:status prints the state without touching the supplier" do
    invoke("suppliers:sync")
    WebMock.reset!
    output = invoke("suppliers:status")

    expect(output).to include("fnc (Fanatic Anime Store)", "robots_policy=permission_granted", "products: 2", "newest 21577")
  end

  it "admin:create creates an admin user with a hashed password and enforces the minimum length" do
    invoke("admin:create", env: { "EMAIL" => "Owner@Example.com", "PASSWORD" => "a-long-enough-passphrase" })
    user = AdminUser.find_by!(email: "owner@example.com")

    expect(user.password_digest).not_to include("a-long-enough-passphrase")
    expect(user.authenticate("a-long-enough-passphrase")).to eq(user)
    expect { invoke("admin:create", env: { "EMAIL" => "x@example.com", "PASSWORD" => "short" }) }.to raise_error(ActiveRecord::RecordInvalid)
  end
end
