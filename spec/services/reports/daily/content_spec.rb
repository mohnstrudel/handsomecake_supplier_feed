require "rails_helper"

# What the daily report shows, from the database alone: what happened in its
# period and how things stand when it is built.
RSpec.describe Reports::Daily::Content do
  # 06:30 in Berlin.
  let(:now) { Time.utc(2026, 12, 13, 5, 30) }
  let(:start) { now - 24.hours }

  around { |example| travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => "handsomecake.myshopify.com") { example.run } } }

  def content(from: start, to: now) = described_class.new(period_start: from, period_end: to).call

  def listing(**attributes) = create(:product, :published, **attributes)

  def prepare(product = listing, **attributes) = create(:prepared_product, supplier_product: product, **attributes)

  def image(prepared, status, position:, thumbnail: nil, original: nil)
    product_image = create(:product_image, product: prepared.supplier_product, thumbnail_url: thumbnail, original_url: original || "https://cdn.example.com/#{position}.jpg")
    create(:prepared_image, prepared_product: prepared, product_image: product_image, position: position, status: status,
                            reviewed_status: status == "approved" ? "approved" : status)
  end

  def push(prepared, status:, action: "create", dry_run: true, steps: [], problems: [], at: now - 1.hour, product_status: nil, shop_id: prepared.shop_product&.shopify_product_id)
    prepared.shop_pushes.create!(dry_run: dry_run, status: status, action: action, started_by: "owner@example.com", steps: steps, problems: problems,
                                 shopify_product_id: shop_id, product_status: product_status, finished_at: at, created_at: at)
  end

  def link(prepared, number, origin: "created")
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{number}", origin: origin, linked_by: "owner@example.com")
    prepared
  end

  def blocker(code) = { "code" => code, "detail" => "#{code} stands in the way.", "blocks" => true }
  def note(code, detail = "#{code}.") = { "code" => code, "detail" => detail, "blocks" => false }
  def sends = [ { "name" => "create_product", "status" => "planned" } ]

  # Every Float and every key that is not a string in a value.
  def unsafe(value, path = "content")
    case value
    when Hash then value.flat_map { |key, inner| key.is_a?(String) ? unsafe(inner, "#{path}.#{key}") : [ "#{path}: key #{key.inspect}" ] }
    when Array then value.each_with_index.flat_map { |inner, index| unsafe(inner, "#{path}[#{index}]") }
    when String, Integer, true, false, nil then []
    else [ "#{path}: #{value.class}" ]
    end
  end

  describe "the new products" do
    it "are the listings the import took in during the period, newest first, each with what a person needs to judge it" do
      ready = prepare(listing(original_title: "Supplier's Messmer"), title: "Elden Ring - Messmer | 1:6 Statue", state: "ready", created_at: now - 2.hours)
      link(ready, 7001)
      image(ready, "manual_review", position: 1, thumbnail: "https://cdn.example.com/thumb-1.jpg")
      image(ready, "excluded", position: 2, thumbnail: "https://cdn.example.com/thumb-2.jpg")
      image(ready, "approved", position: 3, thumbnail: "https://cdn.example.com/thumb-3.jpg", original: "https://cdn.example.com/3.jpg")
      image(ready, "approved", position: 4, thumbnail: "https://cdn.example.com/thumb-4.jpg")
      create(:prepared_variant, prepared_product: ready, name: "Regular / 1:6", sku: "dragon-messmer", position: 0, supplier_price_usd: "609.00",
                                price_eur: "649.00", price_status: "calculated")
      create(:prepared_variant, prepared_product: ready, name: "Deluxe / 1:6", sku: "dragon-messmer-dx", position: 1, supplier_price_usd: nil,
                                price_eur: "699.00", price_status: "manual_required")
      create(:prepared_variant, prepared_product: ready, name: "Withdrawn", position: 2, status: "withdrawn")
      push(ready, status: "planned", action: "create", steps: sends, at: now - 90.minutes, product_status: nil)
      push(ready, status: "planned", action: "complete", steps: sends, at: now - 80.minutes, product_status: "DRAFT")

      reviewed = prepare(listing(original_title: "Supplier's <b>Reze</b>"), state: "review", created_at: now - 3.hours, review_reasons: [
        { "code" => "franchise_unknown", "detail" => "No franchise could be determined." },
        { "code" => "few_images_left", "detail" => "Few left.", "acknowledged" => true, "acknowledged_by" => "owner@example.com" }
      ])
      image(reviewed, "manual_review", position: 1)
      reviewed.steps.create!(name: "analysis", status: "blocked", blocked_reason: "ai_budget")
      reviewed.steps.create!(name: "description", status: "blocked", blocked_reason: "waiting_for_analysis")
      push(reviewed, status: "blocked", problems: [ blocker("franchise_not_in_shop"), note("release_date_assumed") ])

      excluded = prepare(state: "excluded", exclusion_reasons: [ { "code" => "explicit_content", "detail" => "Not for the shop." } ], created_at: now - 4.hours)
      image(excluded, "approved", position: 1, thumbnail: "https://cdn.example.com/excluded.jpg")

      gone = create(:prepared_product, import_key: "fnc:31337", state: "review", created_at: now - 5.hours)
      written = prepare(title: "Written", created_at: now - 6.hours)
      push(written, status: "done", dry_run: false, steps: [ { "name" => "create_product", "status" => "ok" } ])
      prepare(title: "Taken in the day before", created_at: start - 1.second)

      news = content["new_products"]

      expect(news["total"]).to eq(5)
      expect(news["items"].map { |item| item["id"] }).to eq([ ready.id, reviewed.id, excluded.id, gone.id, written.id ])
      first, second, third, fourth, fifth = news["items"]

      expect(first).to eq(
        "id" => ready.id, "title" => "Elden Ring - Messmer | 1:6 Statue", "state" => "ready", "hold" => nil, "listing_id" => ready.supplier_product.id,
        "codes" => [], "image_url" => "https://cdn.example.com/thumb-3.jpg", "supplier_url" => ready.supplier_product.source_url,
        "shop" => { "origin" => "created", "url" => "https://handsomecake.myshopify.com/admin/products/7001", "status" => "DRAFT", "missing" => false, "read_at" => (now - 80.minutes).iso8601 },
        "dry_run" => { "verdict" => "would_complete", "blockers" => [], "pushed" => true },
        "variants" => [
          { "name" => "Regular / 1:6", "sku" => "dragon-messmer", "supplier_price_usd" => "609.0", "price_eur" => "649.0", "price_status" => "calculated" },
          # No price is shown where the variant is not priced, and no supplier's price is filled in.
          { "name" => "Deluxe / 1:6", "sku" => "dragon-messmer-dx", "supplier_price_usd" => nil, "price_eur" => nil, "price_status" => "manual_required" }
        ]
      )
      # The supplier's title where nothing was prepared, the open reasons and those its steps wait for.
      expect(second).to include(
        "title" => "Supplier's <b>Reze</b>", "state" => "review", "codes" => %w[franchise_unknown ai_budget], "image_url" => nil, "shop" => nil,
        "dry_run" => { "verdict" => "dry_run_blocked", "blockers" => [ "franchise_not_in_shop" ], "pushed" => true }, "variants" => []
      )
      # An excluded product shows why, and no image.
      expect(third).to include("state" => "excluded", "codes" => [ "explicit_content" ], "image_url" => nil, "dry_run" => { "verdict" => nil, "blockers" => [], "pushed" => false })
      # Without a listing: no page in the admin interface and no supplier's link.
      expect(fourth).to include("title" => "fnc:31337", "listing_id" => nil, "supplier_url" => nil)
      # The shop no longer has it (#171): said, with the time, and not among the drafts.
      expect(content["waiting"]["drafts"]["total"]).to eq(1)
      looked(ready, :missing, at: now - 70.minutes)
      expect(content["new_products"]["items"].first["shop"]).to include("status" => nil, "missing" => true, "read_at" => (now - 70.minutes).iso8601)
      expect(content["waiting"]["drafts"]).to eq("items" => [], "total" => 0)
      # The latest push is a write: no dry run says anything.
      expect(fifth).to include("dry_run" => { "verdict" => nil, "blockers" => [], "pushed" => true })
    end

    it "say how many new listings the scheduled run has not taken in, counted as it counts them" do
      prepare(listing(first_seen_at: now - 1.day))
      listing(first_seen_at: now - 1.day)
      listing(first_seen_at: now - 2.days)
      listing(first_seen_at: Time.utc(2026, 11, 30, 12))

      expect(content["new_products"]).to include("not_taken_in" => nil, "since" => nil)
      with_env("IMPORT_AUTOMATION_SINCE" => "2026-12-01") do
        expect(content["new_products"]).to include("not_taken_in" => 2, "since" => "2026-12-01")
        expect(content["new_products"]["not_taken_in"]).to eq(Imports::Automation::Selection.new.new_listings.count)
      end
    end

    it "is an empty list, not an invented one, when nothing is new" do
      prepare(title: "Older", created_at: start - 1.hour)

      expect(content["new_products"]).to include("items" => [], "total" => 0)
    end

    it "shows the first approved image only, at an https URL, and none of a product without one" do
      original = prepare(created_at: now - 1.hour)
      image(original, "approved", position: 1, original: "https://cdn.example.com/only-original.jpg")
      plain = prepare(created_at: now - 2.hours)
      image(plain, "approved", position: 1, thumbnail: "http://cdn.example.com/plain.jpg")
      undecided = prepare(created_at: now - 3.hours)
      image(undecided, "manual_review", position: 1, thumbnail: "https://cdn.example.com/undecided.jpg")
      left_out = prepare(created_at: now - 4.hours)
      image(left_out, "excluded", position: 1, thumbnail: "https://cdn.example.com/left-out.jpg")

      urls = content["new_products"]["items"].to_h { |item| [ item["id"], item["image_url"] ] }

      expect(urls).to eq(original.id => "https://cdn.example.com/only-original.jpg", plain.id => nil, undecided.id => nil, left_out.id => nil)
    end

    it "holds at most NEW_PRODUCTS rows and says how many there are" do
      stub_const("#{described_class}::NEW_PRODUCTS", 2)
      3.times { |index| prepare(created_at: now - (index + 1).hours) }

      expect(content["new_products"]).to include("total" => 3)
      expect(content["new_products"]["items"].size).to eq(2)
    end
  end

  describe "the joined listings" do
    let(:supplier) { create(:fnc_supplier) }

    def proposal(old, fresh) = SuccessorCandidate.create!(
      prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product,
      evidence: Imports::Successors::Evidence.call(old, fresh).to_h, basis: Imports::Successors::Rule.predecessors(fresh).sole.basis
    )

    # A decision is logged at the time it is made; the period ends before now.
    def logged_at(time, **where) = ImportDecision.where(where).update_all(created_at: time)

    it "are the joins and undos of the period, from the log, with what each rested on and never who made it" do
      old = closed_preorder(supplier: supplier)
      fresh = new_listing(supplier: supplier)
      former = old.supplier_product
      joined = fresh.supplier_product
      Imports::Decisions.new(old, by: Imports::Successors::AUTOMATIC).join_successor(proposal(old, fresh), carried_by: "identical_photos")
      logged_at(now - 3.hours, action: "join_successor")
      Imports::Decisions.new(old.reload, by: "owner@example.com").undo_join(SuccessorCandidate.sole)
      logged_at(now - 1.hour, action: "undo_join")
      before = closed_preorder(supplier: supplier, character: "Reze")
      Imports::Decisions.new(before, by: "owner@example.com").join_successor(proposal(before, new_listing(supplier: supplier, character: "Reze")))
      logged_at(start - 1.hour, prepared_product_id: before.id)

      listings = content["joined_listings"]

      expect(listings["total"]).to eq(2)
      expect(listings["items"]).to match([
        hash_including("id" => old.id, "action" => "join_successor", "at" => (now - 3.hours).iso8601, "listing_id_joined" => joined.id,
                       "former_listing_id" => former.id, "automatic" => true, "carried_by" => "identical_photos", "identical" => 3, "similar" => 0),
        hash_including("id" => old.id, "action" => "undo_join", "at" => (now - 1.hour).iso8601, "listing_id_joined" => joined.id,
                       "former_listing_id" => former.id, "automatic" => false)
      ])
      expect(listings["items"].last).not_to include("identical", "similar")
      expect(listings.to_json).not_to include("@")
    end

    it "say on which model answer a join by itself rested" do
      old = closed_preorder(supplier: supplier)
      fresh = new_listing(supplier: supplier, files: %w[one two three])
      candidate = proposal(old, fresh)
      candidate.update!(answer: { "result" => "answered", "photos" => { "old" => 3, "new" => 3 }, "same_statue" => "yes", "likelihood" => 96, "differences" => [] })
      Imports::Decisions.new(old, by: Imports::Successors::AUTOMATIC).join_successor(candidate, carried_by: "model")
      logged_at(now - 1.hour)

      expect(content["joined_listings"]["items"].sole).to include("carried_by" => "model", "likelihood" => 96, "automatic" => true)
    end
  end

  describe "the numbers of the period" do
    it "count what happened from the start of the period, and not at its end" do
      seen = [ start, now - 1.hour, now ].map { |at| listing(first_seen_at: at) }
      create(:product_change, product: seen[0], change_type: "created", detected_at: now - 1.hour)
      2.times { create(:product_change, product: seen[0], change_type: "price_change", detected_at: now - 1.hour) }
      create(:product_change, product: seen[1], change_type: "price_change", detected_at: start)
      create(:product_change, product: seen[1], change_type: "availability_change", detected_at: now)
      create(:product_change, product: seen[2], change_type: "availability_change", detected_at: start - 1.second)

      again = prepare(created_at: start - 1.day)
      again.steps.create!(name: "analysis", status: "succeeded", finished_at: now - 2.hours)
      idle = prepare(created_at: start - 1.day)
      idle.steps.create!(name: "analysis", status: "succeeded", finished_at: start - 1.minute)
      fresh = prepare(created_at: now - 1.hour)
      fresh.steps.create!(name: "analysis", status: "succeeded", finished_at: now - 30.minutes)

      ImportRun.create!(stage: "dry_run", status: "done", trigger: "scheduler", started_at: now - 2.hours, finished_at: now - 2.hours, batch_limit: 10,
                        counts: { "listings_new" => 2, "steps_run" => 5 })
      ImportRun.create!(stage: "dry_run", status: "failed", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 1.hour, batch_limit: 10,
                        counts: { "steps_run" => 1, "dry_runs_blocked" => 1 })
      ImportRun.create!(stage: "dry_run", status: "done", trigger: "scheduler", started_at: start - 1.hour, finished_at: start - 1.hour, batch_limit: 10,
                        counts: { "steps_run" => 100 })

      push(again, status: "done", dry_run: false, at: now - 3.hours)
      push(again, status: "incomplete", action: "complete", dry_run: false, at: now - 2.hours)
      push(fresh, status: "blocked", action: nil, dry_run: false, at: now - 1.hour)
      push(fresh, status: "planned", at: now - 1.hour)
      push(idle, status: "done", dry_run: false, at: start - 1.minute)

      stocked = stocked_product(skus: %w[a-1 a-2], origin: "created", managed: true, now: now)
      stocked.shop_variants.each { |variant| started_with(variant, at: now - 1.hour) }
      started_with(stocked.shop_variants.first, at: start - 1.minute)

      expect(content["numbers"]).to eq(
        # Neither has the date of a first picture, as before the backfill.
        "listings_first_seen" => 2, "listings_old_at_first_sight" => 0,
        "listings_changed" => 2, "changes_by_kind" => { "price_change" => 2 },
        # The stocked product was taken in at the end of the period, which is not part of it.
        "prepared_taken_in" => 1,
        "prepared_again" => 1,
        "scheduled_runs" => { "done" => 1, "failed" => 1 },
        "scheduled_run_counts" => { "listings_new" => 2, "steps_run" => 6, "dry_runs_blocked" => 1 },
        "shop_writes" => { "complete" => { "incomplete" => 1 }, "create" => { "done" => 1 }, "none" => { "blocked" => 1 } },
        "stock_entries" => { "starting_stock" => 2 }
      )
    end

    # #114.
    it "tell how many of the listings first seen in the period were old at first sight" do
      at = now - 1.hour
      [ nil, at - 1.minute, at - 7.days, at - 7.days - 1.second, at - 1.year ].each { |picture| listing(first_seen_at: at, first_picture_at: picture) }
      listing(first_seen_at: start - 1.second, first_picture_at: start - 1.year)
      listing(first_seen_at: start - 1.second, first_picture_at: start - 1.minute)

      expect(content["numbers"]).to include("listings_first_seen" => 5, "listings_old_at_first_sight" => 2)
    end

    it "show each row once when one report follows the other" do
      middle = now - 12.hours
      [ start, middle - 1.second, middle, now - 1.second ].each { |at| create(:product_change, detected_at: at) }

      first = content(from: start, to: middle)
      second = content(from: middle, to: now)

      expect(first["numbers"]["listings_changed"]).to eq(2)
      expect(second["numbers"]["listings_changed"]).to eq(2)
      expect(content(from: start, to: now)["numbers"]["listings_changed"]).to eq(4)
    end
  end

  describe "the problems" do
    it "name what went wrong in the period, each once, without who asked" do
      ImportRun.create!(stage: "dry_run", status: "failed", trigger: "scheduler", started_at: now - 3.hours, finished_at: now - 3.hours, batch_limit: 10,
                        updated_at: now - 3.hours, notes: [ { "code" => "error", "detail" => "RuntimeError: #{'x' * 300}" } ])
      ImportRun.create!(stage: "dry_run", status: "done", trigger: "scheduler", started_at: now - 2.hours, finished_at: now - 2.hours, batch_limit: 10,
                        updated_at: now - 2.hours, ai_stop: "ai_budget", shop_stop: "shop_refused")
      # Started before the period, found broken off in it.
      broken = ImportRun.create!(stage: "dry_run", status: "running", trigger: "scheduler", started_at: start - 30.minutes, batch_limit: 10)
      broken.update!(status: "interrupted", finished_at: start - 20.minutes, updated_at: start + 30.minutes)
      ImportRun.create!(stage: "dry_run", status: "failed", trigger: "scheduler", started_at: start - 2.hours, finished_at: start - 1.hour, batch_limit: 10,
                        updated_at: start - 1.hour)

      fnc = create(:supplier, name: "FNC", last_successful_sync_at: now - 3.hours)
      create(:supplier, name: "Current", last_successful_sync_at: now - 30.minutes)
      create(:supplier, name: "Off", active: false, last_successful_sync_at: nil)
      create(:sync_run, supplier: fnc, status: "failed", started_at: now - 2.hours, finished_at: now - 2.hours, updated_at: now - 2.hours,
                        error_summary: [ { "scope" => "run", "message" => "Http::StatusError: 503", "at" => (now - 2.hours).iso8601 } ], errors_count: 1)
      create(:sync_run, supplier: fnc, status: "succeeded", started_at: now - 1.hour)

      written = prepare(listing(supplier: fnc), title: "Written")
      push(written, status: "failed", dry_run: false, problems: [ blocker("shop_throttled") ], at: now - 2.hours)
      push(written, status: "incomplete", action: "complete", dry_run: false, problems: [ note("media_failed") ], at: now - 1.hour)
      push(written, status: "done", action: "complete", dry_run: false, at: now - 30.minutes)

      asked = prepare(listing(supplier: fnc), title: "Asked")
      broken_off = asked.shop_push_requests.create!(dry_run: true, requested_by: "owner@example.com", started_at: now - 30.minutes)
      asked.shop_push_requests.create!(dry_run: true, requested_by: "owner@example.com", started_at: now - 5.minutes)
      asked.shop_push_requests.create!(dry_run: true, requested_by: "owner@example.com", started_at: start - 15.minutes)
      asked.shop_push_requests.create!(dry_run: true, requested_by: "owner@example.com", started_at: now - 2.hours, finished_at: now - 2.hours)

      job = SolidQueue::Job.create!(queue_name: "default", class_name: "ShopPushJob", arguments: {})
      SolidQueue::FailedExecution.create!(job: job, error: { "exception_class" => "Net::ReadTimeout", "message" => "owner@example.com" }, created_at: now - 1.hour)

      DailyReport.create!(day: Date.new(2026, 12, 12), period_start: start - 24.hours, period_end: start, content: { "version" => 1 },
                          status: "failed", attempts: 3, error: { "class" => "Net::SMTPAuthenticationError", "message" => "535" })

      problems = content["problems"]

      expect(problems["runs"]["total"]).to eq(2)
      interrupted, failed = problems["runs"]["items"]
      expect(interrupted).to include("id" => broken.id, "status" => "interrupted")
      expect(failed).to include("status" => "failed", "trigger" => "scheduler", "started_at" => (now - 3.hours).iso8601)
      expect(failed["notes"].first["detail"].length).to eq(described_class::TEXT)
      expect(problems["stops"]).to eq(
        "model" => [ { "code" => "ai_budget", "text" => Imports::Automation::MODEL_STOPS["ai_budget"], "runs" => 1 } ],
        "shop" => [ { "code" => "shop_refused", "text" => Imports::Automation::SHOP_STOPS["shop_refused"], "runs" => 1 } ]
      )
      expect(problems["syncs"]).to eq("items" => [
        { "supplier" => "FNC", "mode" => "incremental", "status" => "failed", "started_at" => (now - 2.hours).iso8601, "errors" => 1, "error" => "Http::StatusError: 503" }
      ], "total" => 1)
      expect(problems["feeds_out_of_date"]).to eq([ { "name" => "FNC", "last_successful_sync_at" => (now - 3.hours).iso8601 } ])
      expect(problems["writes"]["items"].map { |item| item.slice("id", "title", "action", "status", "codes") }).to eq([
        { "id" => written.id, "title" => "Written", "action" => "create", "status" => "failed", "codes" => [ "shop_throttled" ] },
        { "id" => written.id, "title" => "Written", "action" => "complete", "status" => "incomplete", "codes" => [ "media_failed" ] }
      ])
      expect(problems["requests"]).to eq("items" => [
        { "id" => asked.id, "title" => "Asked", "state" => "new", "hold" => nil, "listing_id" => asked.supplier_product.id,
          "write" => false, "started_at" => broken_off.started_at.iso8601 }
      ], "total" => 1)
      expect(problems["failed_jobs"]).to eq("ShopPushJob" => 1)
      expect(problems["previous_report"]).to eq("day" => "2026-12-12", "status" => "failed", "attempts" => 3, "error_class" => "Net::SMTPAuthenticationError")
      expect(problems.to_json).not_to include("@")
    end

    # A report is of its period: a feed is out of date as it stood when the period ended, not when the report is
    # built (a report built again later, or a preview of an earlier period). The limit is the status line's: twice
    # the hour of the synchronisation and a quarter of an hour (Admin::StatusLine.stale_suppliers).
    it "name the feeds that were out of date when the period ended, to the second, whatever the time is now" do
      ended = now - 6.hours
      limit = Ops::Check.too_old_after(Admin::StatusLine::SYNC)
      expect(limit).to eq(2.hours + 15.minutes)
      create(:supplier, name: "At the limit", last_successful_sync_at: ended - limit)
      create(:supplier, name: "Past the limit", last_successful_sync_at: ended - limit - 1.second)
      create(:supplier, name: "Read since", last_successful_sync_at: ended + 1.hour)
      create(:supplier, name: "Read just now", last_successful_sync_at: now - 1.minute)

      expect(Time.current).to eq(now)
      # At the time the report is built, three of them are older than the limit.
      expect(Admin::StatusLine.stale_suppliers(now).map(&:name)).to eq([ "At the limit", "Past the limit", "Read since" ])
      feeds = content(from: ended - 24.hours, to: ended).dig("problems", "feeds_out_of_date")

      expect(feeds).to eq([ { "name" => "Past the limit", "last_successful_sync_at" => (ended - limit - 1.second).iso8601 } ])
      # A second later the one at the limit is past it.
      expect(content(from: ended - 24.hours, to: ended + 1.second).dig("problems", "feeds_out_of_date").map { |feed| feed["name"] })
        .to eq([ "At the limit", "Past the limit" ])
    end

    it "name the daily run's jobs of the report's day that are not finished, with the status and the error's class" do
      day = Date.new(2026, 12, 13)
      job = ->(name, status, **attributes) { DailyJobRun.create!(day: day, job: name, status: status, due_at: now - 3.hours, **attributes) }
      job.call("stock_listings", "waiting", attempts: 0, started_at: now - 3.hours, summary: { "read" => 12, "deferred" => 3 })
      job.call("listings", "blocked", attempts: 1, started_at: now - 3.hours, finished_at: now - 3.hours,
                                      error: { "class" => "Http::BlockedError", "message" => "The supplier refused (HTTP 403)." })
      job.call("shop_stock", "not_configured", attempts: 1, started_at: now - 1.hour, finished_at: now - 1.hour)
      job.call("report", "running", attempts: 1, started_at: now)
      DailyJobRun.create!(day: day - 1, job: "shop_stock", status: "failed", due_at: now - 25.hours, attempts: 3, started_at: now - 25.hours, finished_at: now - 25.hours)

      expect(content["problems"]["daily_jobs"]).to eq([
        { "job" => "stock_listings", "status" => "waiting", "error_class" => nil },
        { "job" => "listings", "status" => "blocked", "error_class" => "Http::BlockedError" }
      ])
    end

    # #110: found by the daily run (Stock::NotFoundCheck), kept on the supplier's row.
    it "name the suppliers of which many listings behind the stock were not found at once in the period, and none found outside it" do
      expect(content["problems"]["not_found_held"]).to eq([])

      create(:supplier, name: "Later", not_found_held_at: now - 2.hours, not_found_held_open: 7)
      create(:supplier, name: "First", not_found_held_at: start, not_found_held_open: 6)
      create(:supplier, name: "Before", not_found_held_at: start - 1.second, not_found_held_open: 9)
      create(:supplier, name: "Never")

      expect(content["problems"]["not_found_held"]).to eq([
        { "supplier" => "First", "at" => start.iso8601, "open" => 6 },
        { "supplier" => "Later", "at" => (now - 2.hours).iso8601, "open" => 7 }
      ])
    end

    it "name no daily job when the daily run finished them, or has no rows for the day" do
      expect(content["problems"]["daily_jobs"]).to eq([])

      %w[stock_listings listings shop_stock].each do |name|
        DailyJobRun.create!(day: Date.new(2026, 12, 13), job: name, status: "done", due_at: now - 3.hours, attempts: 1, started_at: now - 3.hours, finished_at: now - 2.hours)
      end
      expect(content["problems"]["daily_jobs"]).to eq([])
    end

    it "say nothing of a previous report that was sent, or not tried" do
      DailyReport.create!(day: Date.new(2026, 12, 12), period_start: start - 24.hours, period_end: start, content: { "version" => 1 },
                          not_sent_reason: "no_recipient")

      expect(content["problems"]["previous_report"]).to be_nil
    end
  end

  describe "how things stand" do
    it "leaves a product that is active in the shop out of the review cases (#180)" do
      waits, active = Array.new(2) { prepare(state: "review", review_reasons: [ { "code" => "model_concerns" } ]) }
      active.create_shop_product!(shopify_product_id: "gid://shopify/Product/9100", origin: "created", linked_by: "owner@example.com")
      active.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "owner@example.com", shopify_product_id: "gid://shopify/Product/9100", product_status: "ACTIVE")

      expect(content["review"]).to include("count" => 1, "by_reason" => { "model_concerns" => 1 })
      expect(content["review"]["products"]["items"].map { |item| item["id"] }).to eq([ waits.id ])
    end

    it "lists the review cases with their open reasons, and the failed products with the step and the error's class" do
      first = prepare(state: "review", review_reasons: [ { "code" => "franchise_unknown" }, { "code" => "price_missing" } ])
      second = prepare(state: "review", review_reasons: [ { "code" => "franchise_unknown" }, { "code" => "copy_length", "acknowledged" => true } ])
      failing = prepare(state: "failed")
      failing.steps.create!(name: "analysis", status: "failed", error: { "class" => "Ai::ResponseError", "message" => "secret answer" })
      failing.steps.create!(name: "franchise", status: "succeeded")

      review = content["review"]

      expect(review["count"]).to eq(2)
      expect(review["by_reason"]).to eq("franchise_unknown" => 2, "price_missing" => 1)
      expect(review["products"]["items"].map { |item| [ item["id"], item["codes"] ] }).to eq([ [ first.id, %w[franchise_unknown price_missing] ], [ second.id, [ "franchise_unknown" ] ] ])
      expect(review["failed"]["items"]).to eq([
        { "id" => failing.id, "title" => failing.supplier_product.original_title, "state" => "failed", "hold" => nil, "listing_id" => failing.supplier_product.id,
          "steps" => [ { "step" => "analysis", "error_class" => "Ai::ResponseError" } ] }
      ])
      expect(review.to_json).not_to include("secret answer")
    end

    it "lists what the shop's products lack, from each product's latest push that creates or completes it" do
      lacking = prepare(state: "ready")
      push(lacking, status: "blocked", problems: [ blocker("franchise_not_in_shop"), note("translation_missing"), blocker("shop_throttled") ])
      push(lacking, status: "planned", action: "activate", problems: [ blocker("edition_not_in_shop") ], at: now - 30.minutes)
      settled = prepare(state: "ready")
      push(settled, status: "blocked", problems: [ blocker("franchise_not_in_shop") ], at: now - 2.hours)
      push(settled, status: "planned", steps: sends)
      written = prepare(state: "review")
      push(written, status: "incomplete", action: "complete", dry_run: false, problems: [ note("translation_missing") ])
      excluded = prepare(state: "excluded")
      push(excluded, status: "blocked", problems: [ blocker("franchise_not_in_shop") ])
      prepare(notes: [ { "code" => "release_date_assumed", "detail" => "2027-03-31 stands in for it." } ])
      prepare(state: "excluded", notes: [ { "code" => "release_date_assumed" } ])

      metadata = content["missing_metadata"]

      expect(metadata["products"]).to eq(2)
      expect(metadata["codes"].map { |entry| [ entry["code"], entry["products"]["items"].map { |item| item["id"] } ] }).to eq([
        [ "franchise_not_in_shop", [ lacking.id ] ], [ "translation_missing", [ lacking.id, written.id ] ]
      ])
      expect(metadata["release_date_assumed"]).to eq(1)
    end

    it "says what waits, as the dashboard and the lists count it" do
      world = shop_in_every_state(now: now)
      world[:waiting].steps.create!(name: "analysis", status: "blocked", blocked_reason: "ai_disabled")
      world[:waiting].steps.create!(name: "description", status: "blocked", blocked_reason: "waiting_for_analysis")
      paused = prepare(state: "review", hold: "paused")
      # A draft whose activation was tried in a dry run.
      push(world[:refused], status: "blocked", action: "activate", problems: [ blocker("images_not_ready") ], at: now - 10.minutes, product_status: "DRAFT")

      waiting = content["waiting"]

      expect(waiting["waiting"]).to match(
        "total" => 1, "by_reason" => [ { "step" => "analysis", "reason" => "ai_disabled", "count" => 1 } ],
        "products" => { "items" => [ hash_including("id" => world[:waiting].id, "codes" => [ "ai_disabled" ]) ], "total" => 1 }
      )
      expect(waiting["new"]).to eq(1)
      expect(waiting["paused"]).to eq(1)
      ready = waiting["ready_not_in_shop"]
      expect(ready["total"]).to eq(Admin::ShopNumbers.new.ready_not_in_shop)
      expect(ready["dry_runs"]).to eq(Admin::ShopLinks.dry_run_counts(Admin::ShopLinks.prepared(PreparedProduct.in_state("ready"), "no")))
      expect(ready["would_create"]["items"].map { |item| item["id"] }).to eq([])
      expect(ready["blocked"]["items"].map { |item| item.slice("id", "blockers") }).to eq([ { "id" => world[:ready_blocked].id, "blockers" => [] } ])
      expect(waiting["drafts"]).to match("items" => [
        hash_including("id" => world[:refused].id, "url" => "https://handsomecake.myshopify.com/admin/products/7008", "read_at" => (now - 10.minutes).iso8601,
                       "activation" => { "status" => "blocked", "blockers" => [ "images_not_ready" ] })
      ], "total" => 1)
      expect(paused.reload.hold).to eq("paused")
    end

    it "lists the open proposals of a successor listing with both products and what the evidence says" do
      supplier = create(:fnc_supplier)
      old = closed_preorder(supplier: supplier)
      fresh = new_listing(supplier: supplier, files: %w[front back other])
      SuccessorCandidate.create!(
        prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product, basis: {},
        evidence: { "identical" => [ %w[a b], %w[c d] ], "similar" => [] }, reasons: %w[switch_off],
        answer: { "result" => "answered", "same_statue" => "yes", "likelihood" => 93, "differences" => [ { "aspect" => "base", "detail" => "A rock." } ] }
      )
      other = new_listing(supplier: supplier, character: "Reze")
      SuccessorCandidate.create!(prepared_product: old, successor: other, product: other.supplier_product, basis: {}, status: "refused",
                                 decided_by: "owner@example.com", decided_at: now - 1.hour)

      successors = content["waiting"]["successors"]

      expect(successors["total"]).to eq(1)
      expect(successors["items"].sole).to include(
        "id" => old.id, "title" => old.title, "listing_id" => old.supplier_product.id, "identical" => 2, "similar" => 0,
        "answer" => { "result" => "answered", "same_statue" => "yes", "likelihood" => 93 }, "reasons" => [ "switch_off" ],
        "successor" => hash_including("id" => fresh.id, "listing_id" => fresh.supplier_product.id)
      )
    end

    it "says what the titles of an open proposal say, where its row has them (#68)" do
      supplier = create(:fnc_supplier)
      old = closed_preorder(supplier: supplier)
      title = { "version" => "1", "carries" => false, "left" => { "old" => [ "led" ], "new" => [ "led" ] }, "named" => { "old" => true, "new" => false } }
      rows = [ { "title" => title.merge("carries" => true) }, { "title" => title.merge("left" => { "old" => [ "deluxe" ], "new" => [] }) }, { "title" => title }, {} ]
      rows.each_with_index do |evidence, index|
        fresh = new_listing(supplier: supplier, files: [ "file-#{index}" ])
        SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, basis: {}, evidence: evidence)
      end

      items = content["waiting"]["successors"]["items"]

      expect(items.map { |item| item["titles"] }).to eq([ "same", "differs", "unnamed", nil ])
      expect(items.last).not_to have_key("titles")
      expect(items.first["title"]).to eq(old.title)
    end

    it "lists the products whose instalment plan is open, and those still in it, with the sentences stored" do
      skipped = link(prepare(title: "Skipped"), 7101)
      push(skipped, status: "planned", action: "complete", steps: [
        { "name" => "selling_plan", "status" => "skipped", "errors" => [ { "message" => "Seal is not configured (SEAL_API_TOKEN): \"Pre-order\" has to be assigned by hand." } ] }
      ])
      planned = link(prepare(title: "Planned"), 7102)
      push(planned, status: "planned", steps: [ { "name" => "selling_plan", "status" => "planned", "operation" => "seal: append-product-variants",
                                                  "variables" => { "rule" => 99, "product" => "gid://shopify/Product/7102" } } ])
      by_hand = link(prepare(title: "By hand"), 7103)
      push(by_hand, status: "planned", action: "complete", problems: [ note("selling_plan_by_hand", "\"Pre-order\" belongs to another app.") ])
      done = link(prepare(title: "Done"), 7104)
      push(done, status: "planned", action: "complete", steps: [ { "name" => "selling_plan", "status" => "skipped", "errors" => [ { "message" => "old" } ] } ], at: now - 2.hours)
      push(done, status: "done", action: "complete", dry_run: false, steps: [ { "name" => "selling_plan", "status" => "ok", "result" => "Seal's rule lists the product already." } ])
      unlinked = prepare(title: "Not in the shop")
      push(unlinked, status: "planned", steps: [ { "name" => "selling_plan", "status" => "planned" } ])
      still = link(prepare(title: "Still"), 7105)
      push(still, status: "planned", action: "maintain", problems: [ note("still_in_instalment_plan", "The goods are in stock now.") ])
      out = link(prepare(title: "Out"), 7106)
      push(out, status: "planned", action: "maintain", problems: [ note("still_in_instalment_plan") ], at: now - 2.hours)
      push(out, status: "done", action: "maintain", dry_run: false)

      plan = content["instalment_plan"]

      expect(plan["open"]["items"].map { |item| item.slice("title", "step", "sentence", "notes") }).to eq([
        { "title" => "Skipped", "step" => "skipped", "sentence" => "Seal is not configured (SEAL_API_TOKEN): \"Pre-order\" has to be assigned by hand.", "notes" => [] },
        { "title" => "Planned", "step" => "planned", "sentence" => nil, "notes" => [] },
        { "title" => "By hand", "step" => nil, "sentence" => nil, "notes" => [ { "code" => "selling_plan_by_hand", "detail" => "\"Pre-order\" belongs to another app." } ] }
      ])
      expect(plan["still_in_it"]["items"].map { |item| item.slice("title", "detail") }).to eq([ { "title" => "Still", "detail" => "The goods are in stock now." } ])
      expect(plan.to_json).not_to include("rule")
    end

    it "shows the stock as Stock::Status reads it, with the time of the latest reading" do
      due = stocked_product(skus: %w[due-1 due-2], origin: "created", managed: true, now: now)
      due.shop_variants.each { |variant| started_with(variant) }
      shop_stated(due.shop_variants.first, 5, at: now - 20.minutes)
      shop_stated(due.shop_variants.second, 2, at: now - 25.minutes)
      closed = stocked_product(skus: %w[closed-1], origin: "created", managed: true, listing: { availability: "discontinued" }, now: now)
      closed.shop_variants.each { |variant| started_with(variant) && shop_stated(variant, 1, at: now - 30.minutes) }
      stocked_product(skus: %w[observed-1], now: now)
      # A closed listing the shop states 0 for is neither due nor listed.
      at_zero = stocked_product(skus: %w[closed-0], origin: "created", managed: true, listing: { availability: "discontinued" }, now: now)
      at_zero.shop_variants.each { |variant| started_with(variant) && shop_stated(variant, 0, at: now - 30.minutes) }

      stock = content["stock"]
      rows = Stock::Status.rows(now: now)

      expect(stock["counts"]).to eq(Stock::Status.counts(rows))
      expect(stock["read_at"]).to eq((now - 20.minutes).iso8601)
      expect(stock["due"]["items"].map { |item| item.slice("id", "sku", "available", "target", "reason") }).to eq(
        rows.select(&:due?).map { |row| { "id" => row.variant.prepared_variant.prepared_product_id, "sku" => row.sku, "available" => row.available, "target" => row.decision.target, "reason" => row.decision.reason } }
      )
      # A closed listing still on offer is due for 0 (owner, 2026-12-11, confirmed 2026-12-13).
      expect(stock["due"]["items"].map { |item| item.values_at("sku", "target", "reason") }).to eq([ [ "due-1", 2, "cut_back" ], [ "closed-1", 0, "listing_closed" ] ])
      expect(stock["closed"]["items"].map { |item| item["id"] }).to eq([ closed.id ])
    end

    it "says what the model work did and cost, against the budgets, and whether it is on" do
      create(:ai_request, purpose: "content_review", estimated_cost: "0.012", started_at: now - 1.hour)
      create(:ai_request, purpose: "analysis", status: "refused", estimated_cost: "0.003", started_at: now - 2.hours)
      create(:ai_request, :reserved, purpose: "analysis", reserved_cost: "0.05", started_at: now - 3.minutes)
      create(:ai_request, purpose: "analysis", status: "cached", estimated_cost: nil, cost_basis: "none", started_at: now - 3.hours)
      create(:ai_request, estimated_cost: "1.00", started_at: start - 1.minute)
      # The business day before (Berlin) began at 23:00 UTC two days ago.
      create(:ai_request, estimated_cost: "0.20", started_at: Time.utc(2026, 12, 11, 23, 0))
      create(:ai_request, estimated_cost: "0.40", started_at: Time.utc(2026, 12, 2, 12, 0))
      ImageReview.create!(sha256: "a" * 64, provider: "openai", model: "gpt-6-luna", prompt_version: "1", rules_version: "1", status: "approved", basis: "single_image",
                          created_at: now - 1.hour)
      ImageReview.create!(sha256: "b" * 64, provider: "openai", model: "gpt-6-luna", prompt_version: "1", rules_version: "1", status: "excluded", basis: "contact_sheet",
                          created_at: now - 2.hours)

      work = with_env("AI_DAILY_BUDGET_USD" => "4", "AI_MONTHLY_BUDGET_USD" => "40") { content["model_work"] }

      expect(work).to eq(
        "images_analysed" => 2, "images_by_status" => { "approved" => 1, "excluded" => 1 },
        "requests" => 2, "requests_by_purpose" => { "analysis" => 1, "content_review" => 1 }, "cache_hits" => 1,
        "cost_usd" => "0.065",
        "day_before" => { "day" => "2026-12-12", "spent_usd" => "1.2", "limit_usd" => "4.0" },
        "month" => { "spent_usd" => "1.665", "limit_usd" => "40.0" },
        "blocker" => "ai_disabled", "blocker_text" => Imports::Automation::MODEL_STOPS["ai_disabled"]
      )
      with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => "sk-test") do
        expect(content["model_work"]).to include("blocker" => nil, "blocker_text" => nil)
      end
    end
  end

  # #28.
  describe "the scheduled drafts" do
    def attempt(prepared, status:, at:, push: nil)
      run = ImportRun.create!(stage: "drafts", status: "done", trigger: "scheduler", started_at: at - 2.minutes, finished_at: at, updated_at: at, batch_limit: 10,
                              write_stop: (status == "done" ? nil : "write_failed"))
      preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, steps: sends, finished_at: at - 1.minute,
                                             created_at: at - 1.minute)
      ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "handsomecake.myshopify.com", started_at: at - 1.minute,
                             status: status, shop_push: push, finished_at: at)
    end

    it "are those of the period: what was created, what did not end done, what waits, the limits and the stop" do
      created = link(prepare(title: "Created", state: "ready"), 7101)
      write = push(created, status: "done", dry_run: false, steps: [ { "name" => "create_product", "status" => "ok" } ])
      attempt(created, status: "done", at: now - 2.hours, push: write)
      failed = link(prepare(title: "Failed", state: "ready"), 7102)
      broken = push(failed, status: "failed", dry_run: false, problems: [ blocker("seal_failed") ],
                            steps: [ { "name" => "create_product", "status" => "ok" }, { "name" => "selling_plan", "status" => "failed" } ])
      attempt(failed, status: "failed", at: now - 1.hour, push: broken)
      unknown = prepare(title: "Unknown", state: "ready")
      attempt(unknown, status: "unknown", at: now - 30.minutes)
      earlier = prepare(title: "Earlier", state: "ready")
      attempt(earlier, status: "done", at: now - 30.hours)
      waiting = prepare(title: "Waiting", state: "ready", eligibility: "eligible")
      push(waiting, status: "planned", steps: sends, problems: [ note("translation_missing") ])
      AutomationStop.stop!(by: "owner@example.com", now: now - 10.minutes)

      drafts = with_env("IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SINCE" => "2000-01-01", "IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "2") { content["scheduled_drafts"] }

      expect(drafts.slice("stage", "limits", "today", "stop", "write_stops")).to eq(
        "stage" => "drafts", "limits" => { "per_run" => 1, "per_day" => 2 }, "today" => 3,
        "stop" => { "since" => (now - 10.minutes).iso8601 }, "write_stops" => { "write_failed" => 2 }
      )
      expect(drafts["created"]["items"].map { |item| item.values_at("title", "status", "url") }).to eq([ [ "Created", "done", "https://handsomecake.myshopify.com/admin/products/7101" ] ])
      expect(drafts["unfinished"]["items"].map { |item| item.values_at("title", "status", "codes", "steps") }).to eq([
        [ "Failed", "failed", [ "seal_failed" ], [ { "step" => "selling_plan", "status" => "failed" } ] ],
        [ "Unknown", "unknown", [], [] ]
      ])
      expect(drafts["waiting"]).to eq("would_create" => 0, "by_reason" => { "draft_would_lack" => 1 }, "next" => { "items" => [], "total" => 0 })
      expect(drafts.to_json).not_to include("owner@example.com")
    end
  end

  # #121: the distance of side products, through DraftCheck and Admin::ShopNumbers.
  describe "the side products" do
    let(:directory) { Franchises::Directory.new }
    let(:main) { create(:franchise, name: "Main Saga") }
    let(:side) { create(:franchise, name: "Side Story") }
    let(:old_run) { ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 30.days, finished_at: now - 30.days, batch_limit: 1) }
    # A stage that creates drafts, the shop named and a start date: the run creates products.
    let(:drafts) do
      { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SINCE" => "2000-01-01", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP }
    end

    def candidate(title, franchise, **attributes)
      prepared = prepare(listing(first_seen_at: now - 1.day), title: title, franchise: franchise, state: "ready", eligibility: "eligible", **attributes)
      create(:prepared_variant, prepared_product: prepared)
      prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: now - 1.minute, created_at: now - 1.minute,
                                   steps: [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ])
      prepared
    end

    # The 14 days of the product's wait ended so long ago.
    def waited_out(prepared, ended_ago) = DraftWait.create!(prepared_product: prepared, import_run: old_run, waiting_since: now - 14.days - ended_ago)

    def side_products = with_env(drafts) { content["side_products"] }

    before do
      directory.set_standing(main, "main", by: "owner@example.com")
      directory.set_standing(side, "side", by: "owner@example.com")
    end

    it "say that the rule holds, with its numbers, and how many side products wait for their turn as the section of the drafts counts them" do
      link(prepare(title: "Went out", franchise: side), 7301).shop_product.update_columns(created_at: now - 1.hour)
      3.times { |index| candidate("Side #{index}", side) }
      candidate("Main", main)

      report = with_env(drafts) { content }

      expect(report["side_products"]).to eq(
        "in_force" => true, "resting" => nil, "rule" => { "mains_between" => 3, "side_every_hours" => 24, "wait_days" => 14 }, "waiting" => 3,
        "waited_out" => { "total" => 0, "since_last_report" => { "items" => [], "total" => 0 } }, "franchises_not_sorted" => 0
      )
      expect(report["scheduled_drafts"]["waiting"]).to include("would_create" => 1, "by_reason" => { "side_distance" => 3 })
    end

    it "count the products that waited out as the dashboard and Shop import do, and name those whose 14 days ended in the period" do
      before_period = candidate("Before the period", side)
      waited_out(before_period, 3.days)
      at_start = candidate("At its start", side)
      waited_out(at_start, 24.hours)
      in_period = candidate("In the period", side)
      waited_out(in_period, 1.hour)
      # Its days end at the period's end: the next report names it.
      at_end = candidate("At its end", side)
      waited_out(at_end, 0.hours)
      # No longer a person's: paused, marked as main, in the shop; and one whose days are not over.
      waited_out(candidate("Paused", side, hold: "paused"), 1.hour)
      waited_out(candidate("Marked", side, standing: "main"), 1.hour)
      waited_out(link(candidate("In the shop", side), 7302), 1.hour)
      DraftWait.create!(prepared_product: candidate("Still waiting", side), import_run: old_run, waiting_since: now - 13.days)

      found = side_products["waited_out"]

      expect(found["total"]).to eq(4)
      expect(found["total"]).to eq(Admin::ShopNumbers.new.side_waited_out).and eq(Imports::Automation::DraftCheck.new.ids_with("side_waited_out").size)
      expect(found["since_last_report"]["total"]).to eq(2)
      expect(found["since_last_report"]["items"].map { |item| item.values_at("title", "state", "waiting_since") }).to eq([
        [ "At its start", "ready", (now - 14.days - 24.hours).iso8601 ], [ "In the period", "ready", (now - 14.days - 1.hour).iso8601 ]
      ])
      expect(found["since_last_report"]["items"].first.keys).to match_array(%w[id title state hold listing_id waiting_since])
    end

    it "name each product in one report only when one report follows the other" do
      waited_out(candidate("At the border", side), 24.hours)

      earlier = with_env(drafts) { content(from: now - 48.hours, to: now - 24.hours) }["side_products"]["waited_out"]["since_last_report"]
      later = side_products["waited_out"]["since_last_report"]

      expect([ earlier["total"], later["total"] ]).to eq([ 0, 1 ])
    end

    # Named at most once: the days of a product a person had paused, or that was in review, ended without a report naming it.
    it "count a product that was paused or in review when its days ended once it is back, and do not name it" do
      paused = candidate("Paused", side, hold: "paused")
      review = candidate("In review", side, state: "review")
      [ paused, review ].each { |prepared| waited_out(prepared, 30.hours) }
      earlier = with_env(drafts) { content(from: now - 48.hours, to: now - 24.hours) }["side_products"]["waited_out"]
      expect(earlier).to eq("total" => 0, "since_last_report" => { "items" => [], "total" => 0 })

      paused.update!(hold: nil)
      review.update!(state: "ready")

      expect(side_products["waited_out"]).to eq("total" => 2, "since_last_report" => { "items" => [], "total" => 0 })
    end

    it "say why the run creates no product by itself now, as the page \"Franchises\" does, and nothing where it does" do
      expect(side_products["resting"]).to be_nil
      expect(content["side_products"]["resting"]).to eq("stage")
      expect(with_env(drafts.merge("IMPORT_AUTOMATION" => "dry_run")) { content["side_products"] }["resting"]).to eq("stage")
      expect(with_env(drafts.except("IMPORT_AUTOMATION_SHOP")) { content["side_products"] }["resting"]).to eq("shop_not_named")
      expect(with_env(drafts.except("IMPORT_AUTOMATION_SINCE")) { content["side_products"] }["resting"]).to eq("no_start_date")
      AutomationStop.stop!(by: "owner@example.com")
      expect(side_products["resting"]).to eq("stopped")
    end

    it "cap the names and say how many there are" do
      stub_const("#{described_class}::LIST", 2)
      3.times { |index| waited_out(candidate("Waited #{index}", side), (index + 1).hours) }

      found = side_products["waited_out"]

      expect(found["total"]).to eq(3)
      expect(found["since_last_report"]["total"]).to eq(3)
      # The longest wait first.
      expect(found["since_last_report"]["items"].map { |item| item["title"] }).to eq([ "Waited 2", "Waited 1" ])
    end

    it "count the franchises nobody sorted as the page \"Franchises\" does" do
      create_list(:franchise, 2)
      create(:franchise, name: "Proposed", status: "proposed", origin: "model")

      expect(side_products["franchises_not_sorted"]).to eq(2)
      expect(Admin::FranchiseList.new.unsorted).to eq(2)
    end

    # While no franchise is main the rule does not hold: no number of the sorting is read or stored.
    it "say that the rule does not hold while no franchise is main, and give no number of the franchises" do
      directory.set_standing(main, "side", by: "owner@example.com")
      create_list(:franchise, 2)
      waited_out(candidate("Waited earlier", side), 1.hour)
      candidate("Side", side)
      expect(Admin::FranchiseList).not_to receive(:new)

      found = side_products

      expect(found).to include("in_force" => false, "waiting" => 0, "franchises_not_sorted" => nil)
      # What waited out stays a person's, whatever the rule does now.
      expect(found["waited_out"]).to include("total" => 1)
      expect(found["waited_out"]["since_last_report"]["items"].map { |item| item["title"] }).to eq([ "Waited earlier" ])
    end

    it "walk the line of candidates once for both sections" do
      candidate("Side", side)
      walks = 0
      allow_any_instance_of(Imports::Automation::DraftCheck).to receive(:verdicts).and_wrap_original do |original|
        walks += 1
        original.call
      end

      with_env(drafts) { content }

      expect(walks).to eq(1)
    end
  end

  # #29.
  describe "the scheduled activations" do
    # A draft the scheduled run created at the time given, which a push last read as a draft.
    def run_draft(title, number, created:)
      prepared = prepare(title: title, state: "ready", eligibility: "eligible")
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{number}", origin: "created", linked_by: Imports::Automation::BY, created_at: created)
      push(prepared, status: "done", dry_run: false, product_status: "DRAFT", at: created)
      prepared
    end

    def attempt(prepared, status:, at:, push: nil)
      run = ImportRun.create!(stage: "activate", status: "done", trigger: "scheduler", started_at: at - 2.minutes, finished_at: at, updated_at: at, batch_limit: 10,
                              activate_stop: (status == "done" ? nil : "write_failed"))
      preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: Imports::Automation::BY,
                                             steps: [ { "name" => "activate", "status" => "planned" } ], finished_at: at - 1.minute, created_at: at - 1.minute)
      ScheduledActivation.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "handsomecake.myshopify.com", started_at: at - 1.minute,
                                  status: status, shop_push: push, finished_at: at)
    end

    it "are those of the period: what was activated, what did not end done, what becomes due before the next report, the limits and the stop" do
      activated = run_draft("Activated", 7201, created: now - 3.days)
      write = push(activated, status: "done", dry_run: false, action: "activate", product_status: "ACTIVE", problems: [ note("channels_pending") ])
      attempt(activated, status: "done", at: now - 2.hours, push: write)
      failed = run_draft("Failed", 7202, created: now - 3.days)
      attempt(failed, status: "failed", at: now - 1.hour)
      run_draft("Soon", 7203, created: now - 30.hours)
      run_draft("Later", 7204, created: now - 1.hour)
      AutomationStop.stop!(by: "owner@example.com", now: now - 10.minutes)

      activations = with_env("IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "1") { content["scheduled_activations"] }

      expect(activations.slice("stage", "on", "after_hours", "limits", "today", "stop", "activate_stops")).to eq(
        "stage" => "activate", "on" => true, "after_hours" => 48, "limits" => { "per_run" => 1, "per_day" => 10 }, "today" => 2,
        "stop" => { "since" => (now - 10.minutes).iso8601 }, "activate_stops" => { "write_failed" => 1 }
      )
      expect(activations["activated"]["items"].map { |item| item.values_at("title", "status", "url", "codes") }).to eq([
        [ "Activated", "done", "https://handsomecake.myshopify.com/admin/products/7201", [ "channels_pending" ] ]
      ])
      expect(activations["unfinished"]["items"].map { |item| item.values_at("title", "status") }).to eq([ [ "Failed", "failed" ] ])
      expect(activations["due"]["items"].map { |item| item.values_at("title", "due_at") }).to eq([ [ "Soon", (now + 18.hours).iso8601 ] ])
      expect(activations["waiting"]).to include("would_activate" => 0)
      expect(activations["waiting"]["by_reason"]).to include("waiting_time" => 2)
      expect(activations.to_json).not_to include("owner@example.com", "handsomecake.myshopify.com\"")
    end
  end

  # #99.
  it "names an option word the shop has no entry for in the report of the period in which its fifth listing came, and in no other" do
    use = lambda do |word, taken_in|
      product = listing
      create(:product_variant, product: product, options: { "Version" => word })
      prepare(product, created_at: taken_in)
    end
    4.times { use.call("Anime ver.", start - 2.days) }
    4.times { use.call("Bareleg", now - 1.hour) }
    expect(content["missing_metadata"]["option_words"]).to be_nil

    store_shop_values(editions: %w[Regular])
    expect(content["missing_metadata"]["option_words"]).to eq("listings" => 5, "total" => 0, "items" => [])
    use.call("anime", now - 1.hour)
    expect(content["missing_metadata"]["option_words"]).to eq("listings" => 5, "total" => 1, "items" => [ "Anime" ])
    expect(content(from: now, to: now + 1.day)["missing_metadata"]["option_words"]).to include("total" => 0)
  end

  it "has a header with the period, the stage and the last successful synchronisation" do
    create(:supplier, name: "FNC", last_successful_sync_at: now - 40.minutes)

    report = with_env("IMPORT_AUTOMATION" => "dry_run") { content }

    expect(report.slice("version", "day", "period", "time_zone")).to eq(
      "version" => 15, "day" => "2026-12-13", "period" => { "start" => start.iso8601, "end" => now.iso8601 }, "time_zone" => "Europe/Berlin"
    )
    expect(report["header"]).to eq("stage" => "dry_run", "suppliers" => [ { "name" => "FNC", "last_successful_sync_at" => (now - 40.minutes).iso8601 } ])
  end

  it "takes the day of the report in the business time zone" do
    expect(content(from: Time.utc(2026, 12, 13, 22, 0), to: Time.utc(2026, 12, 13, 23, 0))["day"]).to eq("2026-12-14")
    expect(content(from: Time.utc(2026, 12, 13, 21, 0), to: Time.utc(2026, 12, 13, 22, 59))["day"]).to eq("2026-12-13")
  end

  it "caps every list and says how many rows it has" do
    stub_const("#{described_class}::LIST", 2)
    3.times { prepare(state: "review", review_reasons: [ { "code" => "franchise_unknown" } ]) }

    expect(content["review"]["products"]["items"].size).to eq(2)
    expect(content["review"]["products"]["total"]).to eq(3)
  end

  it "is the same after JSON and back, and holds no Float, no symbol and no address" do
    shop_in_every_state(now: now)
    prepared = prepare(created_at: now - 1.hour, title: "Messmer")
    create(:prepared_variant, prepared_product: prepared, supplier_price_usd: "609.00", price_eur: "649.00", price_status: "calculated")
    create(:ai_request, estimated_cost: "0.0125", started_at: now - 1.hour)
    stocked_product(skus: %w[s-1], origin: "created", managed: true, now: now).shop_variants.each { |variant| started_with(variant) && shop_stated(variant, 3) }

    report = content

    expect(unsafe(report)).to eq([])
    expect(JSON.parse(report.to_json)).to eq(report)
    expect(report.to_json).not_to include("@")
  end

  it "reads only: no request, no client that could send one, no row written" do
    shop_in_every_state(now: now)
    prepare(created_at: now - 1.hour)
    [ Shopify::Client, Seal::Client, Ai::Client, Http::Client ].each { |client| expect(client).not_to receive(:new) }
    written = []
    collect = ->(*, payload) { written << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) }

    ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { content }

    expect(written).to eq([])
    expect(a_request(:any, //)).not_to have_been_made
  end

  # #76: the changes of owner switches in the period, from the reader of the
  # settings page, with no address: not who changed them, and no personal value.
  describe "settings" do
    let(:owner) { create_owner(email: "owner@example.com") }

    # A change at a time of the period: the row is written now, and its time
    # set by SQL (a change is never changed through its model).
    def change(key, value, at:)
      confirmed_save(key, value, owner: owner)
      SettingChange.where(id: SettingChange.maximum(:id)).update_all(created_at: at)
    end

    it "lists the changes of owner switches in the period, newest first, and no other setting" do
      change("IMPORT_AI_ENABLED", "true", at: now - 2.hours)
      change("IMPORT_AUTOMATION_DRAFTS_PER_RUN", "2", at: now - 1.hour)
      change("IMPORT_AI_ENABLED", "false", at: start - 1.minute)
      change("SYNC_MAX_PAGES", "12", at: now - 1.hour)

      settings = content["settings"]

      expect(settings["count"]).to eq(2)
      expect(settings["owner_switches"].map { |entry| entry.slice("key", "action", "old_value", "new_value", "source_before", "source_after") }).to eq(
        [ { "key" => "IMPORT_AUTOMATION_DRAFTS_PER_RUN", "action" => "saved", "old_value" => "3", "new_value" => "2", "source_before" => "default", "source_after" => "page" },
          { "key" => "IMPORT_AI_ENABLED", "action" => "saved", "old_value" => "false", "new_value" => "true", "source_before" => "default", "source_after" => "page" } ]
      )
      expect(settings["owner_switches"].first["at"]).to eq((now - 1.hour).iso8601)
      expect(settings["invalid"]).to eq([])
    end

    it "names no one and keeps a personal value out" do
      change("SCRAPER_CONTACT", "contact@example.com", at: now - 1.hour)

      settings = content["settings"]

      expect(settings["owner_switches"].sole).to include("key" => "SCRAPER_CONTACT", "values_kept" => false, "old_value" => nil, "new_value" => nil)
      expect(content.to_json).not_to include("contact@example.com", "owner@example.com")
    end

    it "names a saved value that is no longer accepted" do
      store_setting_row("SYNC_MAX_PAGES", "99")

      expect(content["settings"]["invalid"]).to eq([ "SYNC_MAX_PAGES" ])
    end
  end
end
