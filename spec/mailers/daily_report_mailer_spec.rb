require "rails_helper"

# The mail of the daily report, rendered from the content stored with it.
RSpec.describe DailyReportMailer do
  let(:now) { Time.utc(2026, 12, 13, 5, 30) }

  around { |example| travel_to(now) { with_env("SHOPIFY_SHOP_DOMAIN" => "handsomecake.myshopify.com") { example.run } } }

  # A report built from the database and read back from it, as a delivery reads it.
  def stored_report(day: Date.new(2026, 12, 13))
    content = Reports::Daily::Content.new(period_start: now - 24.hours, period_end: now).call
    DailyReport.create!(day: day, period_start: now - 24.hours, period_end: now, content: content)
    DailyReport.find_by!(day: day)
  end

  def new_product(title: nil, supplier_title: "Supplier's title", image: "https://cdn.example.com/thumb.jpg")
    listing = create(:product, :published, original_title: supplier_title)
    prepared = create(:prepared_product, supplier_product: listing, title: title, state: "ready", created_at: now - 1.hour)
    create(:prepared_variant, prepared_product: prepared, name: "Regular / 1:6", sku: "dragon-messmer", supplier_price_usd: "1609.00",
                              price_eur: "1649.00", price_status: "calculated")
    create(:prepared_variant, prepared_product: prepared, name: "Deluxe / 1:6", sku: "dragon-messmer-dx", price_status: "manual_required")
    create(:prepared_image, prepared_product: prepared, product_image: create(:product_image, product: listing, thumbnail_url: image)) if image
    prepared
  end

  def mail_of(report, to: %w[owner@example.com shop@example.com]) = described_class.report(report, to: to)

  it "has the owner's subject with the report's day, the configured sender and the recipients" do
    mail = with_env("MAIL_FROM" => "HandsomeCake <feed@handsomecake.example>") { mail_of(stored_report(day: Date.new(2026, 1, 5))).message }

    expect(mail.subject).to eq("HandsomeCake | FNC-Neuzugänge | 05.01.2026")
    expect(mail[:from].value).to eq("HandsomeCake <feed@handsomecake.example>")
    expect(mail.to).to eq(%w[owner@example.com shop@example.com])
  end

  it "comes as HTML and as plain text, both from the stored content" do
    prepared = new_product(title: "Elden Ring - Messmer | 1:6 Statue")
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: "owner@example.com")
    report = stored_report
    listing = prepared.supplier_product

    mail = mail_of(report).message
    html = mail.html_part.body.to_s
    text = mail.text_part.body.to_s

    expect(mail.parts.map(&:content_type)).to contain_exactly(a_string_starting_with("text/plain"), a_string_starting_with("text/html"))
    [ html, text ].each do |body|
      expect(body).to include("Elden Ring - Messmer | 1:6 Statue", "dragon-messmer", "1609.00 USD", "1,649.00 EUR", "no price (manual required)")
      # The three links: the page in the admin interface (APP_HOST), the supplier's listing, the product in the shop's admin.
      expect(body).to include("http://www.example.com/admin/products/#{listing.id}/preparation", listing.source_url,
                              "https://handsomecake.myshopify.com/admin/products/7001")
      # Why model work stops, in the sentence the scheduled run uses.
      expect(body).to include("stops, because the AI is switched off (IMPORT_AI_ENABLED)")
    end
    expect(html).to include(%(<img src="https://cdn.example.com/thumb.jpg"))
    expect(html).to include("From 12.12.2026 06:30 to 13.12.2026 06:30 (Europe/Berlin)")
    expect(text).to include("FNC DAILY REPORT, 13.12.2026", "NEW PRODUCTS (1)")
  end

  it "shows what was stored, not what the database says now" do
    prepared = new_product(title: "As it was")
    report = stored_report
    prepared.update_columns(title: "Changed afterwards")

    text = mail_of(report).message.text_part.body.to_s

    expect(text).to include("As it was")
    expect(text).not_to include("Changed afterwards")
  end

  it "escapes every text it shows" do
    new_product(supplier_title: %(Reze <img src=x onerror="alert(1)"> & Denji), image: nil)

    mail = mail_of(stored_report).message
    html = mail.html_part.body.to_s

    expect(html).to include("Reze &lt;img src=x onerror=&quot;alert(1)&quot;&gt; &amp; Denji")
    expect(html).not_to include("<img src=x")
    expect(mail.text_part.body.to_s).to include(%(Reze <img src=x onerror="alert(1)"> & Denji))
  end

  it "says when nothing is new, and renders a stored row whatever sections it has" do
    expect(mail_of(stored_report).message.text_part.body.to_s).to include("Nothing new since the last report.")

    bare = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day, content: { "version" => 1 })
    mail = mail_of(DailyReport.find(bare.id)).message

    expect(mail.subject).to eq("HandsomeCake | FNC-Neuzugänge | 14.12.2026")
    expect(mail.html_part.body.to_s).to include("FNC daily report, 14.12.2026")
    expect(mail.html_part.body.to_s).not_to include("Nothing new")
    expect(mail.text_part.body.to_s).to include("FNC DAILY REPORT, 14.12.2026")
  end

  it "names the daily jobs that were not finished when the report was built, and none of a row of an older version" do
    DailyJobRun.create!(day: Date.new(2026, 12, 13), job: "stock_listings", status: "waiting", due_at: now - 3.hours)
    DailyJobRun.create!(day: Date.new(2026, 12, 13), job: "listings", status: "blocked", due_at: now - 3.hours, attempts: 1, started_at: now - 3.hours,
                        finished_at: now - 3.hours, error: { "class" => "Http::BlockedError", "message" => "The supplier refused." })
    mail = mail_of(stored_report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to include("Daily jobs not finished when the report was built:", "the listings behind the stock: not finished yet",
                              "the other known listings: stopped, the supplier refused (Http::BlockedError)")
      expect(body).not_to include("None in the period.")
    end

    # Version 1 had no daily jobs: the section says nothing of them.
    older = stored_report(day: Date.new(2026, 12, 14))
    older_content = older.content.merge("version" => 1, "problems" => older.content["problems"].except("daily_jobs"))
    old_row = DailyReport.create!(day: Date.new(2026, 12, 15), period_start: now, period_end: now + 1.day, content: older_content)
    text = mail_of(DailyReport.find(old_row.id)).message.text_part.body.to_s
    expect(text).to include("PROBLEMS")
    expect(text).not_to include("Daily jobs")
  end

  # #110.
  it "names a supplier of which many listings were not found at once, in both parts, and renders a stored report from before without it" do
    create(:supplier, name: "FNC", last_successful_sync_at: now - 10.minutes, not_found_held_at: now - 2.hours, not_found_held_open: 7)
    report = stored_report
    mail = mail_of(report).message

    expect(mail.text_part.body.to_s).to include(
      "Listings not found, many at once:\n" \
      "* FNC: 7 listings behind the stock answered \"not found\" at once (13.12.2026 04:30), which points to an outage or a change at the supplier. " \
      "None was read again that day; each is read once a day as before."
    )
    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to include("Listings not found, many at once:", "FNC: 7 listings behind the stock answered", "at once (13.12.2026 04:30)")
      expect(body).not_to include("None in the period.")
    end

    older_content = report.content.merge("version" => 8, "problems" => report.content["problems"].except("not_found_held"))
    old_row = DailyReport.create!(day: Date.new(2026, 12, 15), period_start: now, period_end: now + 1.day, content: older_content)
    DailyReport.find(old_row.id).then do |older|
      [ mail_of(older).message.text_part.body.to_s, mail_of(older).message.html_part.body.to_s ].each do |body|
        expect(body).to include("None in the period.")
        expect(body).not_to include("Listings not found")
      end
    end
  end

  it "says that there were no problems when the daily jobs were finished" do
    DailyJobRun.create!(day: Date.new(2026, 12, 13), job: "listings", status: "done", due_at: now - 3.hours, attempts: 1, started_at: now - 3.hours, finished_at: now - 2.hours)

    text = mail_of(stored_report).message.text_part.body.to_s

    expect(text).to include("None in the period.")
    expect(text).not_to include("Daily jobs")
  end

  it "tells the joined listings of the period and the open proposals, in both parts" do
    supplier = create(:fnc_supplier)
    old = closed_preorder(supplier: supplier)
    fresh = new_listing(supplier: supplier)
    candidate = SuccessorCandidate.create!(
      prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product,
      evidence: Imports::Successors::Evidence.call(old, fresh).to_h, basis: Imports::Successors::Rule.predecessors(fresh).sole.basis
    )
    former = old.supplier_product
    joined = fresh.supplier_product
    Imports::Decisions.new(old, by: Imports::Successors::AUTOMATIC).join_successor(candidate, carried_by: "identical_photos")
    ImportDecision.update_all(created_at: now - 1.hour)
    other_old = closed_preorder(supplier: supplier, character: "Reze", title: "【PRE-ORDER】Singularity Studio Reze")
    other_new = new_listing(supplier: supplier, character: "Reze", title: "【IN STOCK】Singularity Studio Reze", files: %w[one two three])
    SuccessorCandidate.create!(prepared_product: other_old, successor: other_new, product: other_new.supplier_product, former_product: other_old.supplier_product,
                               evidence: { "identical" => [], "similar" => [] }, basis: {}, reasons: %w[photos_do_not_carry not_compared])

    mail = mail_of(stored_report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to match(/joined listings \(1\)/i)
      expect(body).to include("joined by itself", "reads listing #{joined.id} in place of listing #{former.id}, on 3 identical photos")
      expect(body).to include("Successor listings proposed (1)", "photos 0 identical, 0 similar; the model was not asked; not joined by itself: photos do not carry, not compared")
      expect(body).to include("http://www.example.com/admin/products/#{other_new.supplier_product.id}/preparation")
    end
  end

  # #68: the title, the first evidence of a successor pair.
  it "tells a join on the same title, and what the titles of an open proposal say, in both parts" do
    supplier = create(:fnc_supplier)
    old = closed_preorder(supplier: supplier, title: "(PRE-ORDER) Singularity Studio Messmer", files: %w[front])
    fresh = new_listing(supplier: supplier, title: "(IN STOCK) Messmer Singularity", files: %w[other])
    candidate = SuccessorCandidate.create!(
      prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product,
      evidence: Imports::Successors::Evidence.call(old, fresh).to_h, basis: Imports::Successors::Rule.predecessors(fresh).sole.basis
    )
    Imports::Decisions.new(old, by: Imports::Successors::AUTOMATIC).join_successor(candidate, carried_by: "same_title")
    ImportDecision.update_all(created_at: now - 1.hour)
    other_old = closed_preorder(supplier: supplier, character: "Reze", title: "【PRE-ORDER】Singularity Studio Reze Deluxe")
    other_new = new_listing(supplier: supplier, character: "Reze", title: "【IN STOCK】Singularity Studio Reze", files: %w[one two three])
    SuccessorCandidate.create!(prepared_product: other_old, successor: other_new, product: other_new.supplier_product, former_product: other_old.supplier_product,
                               evidence: { "identical" => [], "similar" => [], "title" => Imports::Successors::Titles.call(other_old.supplier_product, other_new.supplier_product).to_h },
                               basis: {}, reasons: %w[photos_do_not_carry not_compared title_differs])

    report = stored_report
    expect(report.content["waiting"]["successors"]["items"].sole).to include("titles" => "differs")
    mail = mail_of(report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to include("joined by itself", "reads listing #{candidate.product_id} in place of listing #{candidate.former_product_id}, on the same title")
      expect(body).to include("title differs; photos 0 identical, 0 similar; the model was not asked; not joined by itself: photos do not carry, not compared, title differs")
    end
  end

  it "renders a stored report of version 3, whose open proposals say nothing of the titles" do
    supplier = create(:fnc_supplier)
    old = closed_preorder(supplier: supplier)
    fresh = new_listing(supplier: supplier, files: %w[one two three])
    SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product,
                               evidence: { "identical" => [], "similar" => [], "title" => { "carries" => true } }, basis: {}, reasons: %w[switch_off])
    content = stored_report.content
    item = content["waiting"]["successors"]["items"].sole
    expect(item).to include("titles" => "same")
    content["waiting"]["successors"]["items"] = [ item.except("titles") ]
    row = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day, content: content.merge("version" => 3))

    mail = mail_of(DailyReport.find(row.id)).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to include("Successor listings proposed (1)", "photos 0 identical, 0 similar; the model was not asked; not joined by itself: switch off")
      expect(body).not_to include("title the same", "title differs")
    end
  end

  # #28.
  it "tells the scheduled drafts in both parts, and renders a stored report of version 4, which has none" do
    prepared = create(:prepared_product, title: "Messmer", state: "ready", supplier_product: create(:product, :published))
    run = ImportRun.create!(stage: "drafts", status: "blocked", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 50.minutes, batch_limit: 10)
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: now - 1.hour)
    ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "handsomecake.myshopify.com", started_at: now - 1.hour,
                           status: "unknown", finished_at: now - 50.minutes)

    report = with_env("IMPORT_AUTOMATION" => "drafts") { stored_report }
    mail = mail_of(report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to match(/scheduled drafts/i)
      expect(body).to include("at most 3 a run and 10 a business day", "Not done (1)", "Messmer",
                              "unknown: its process stopped during the write, look in the shop for it before anything is pushed")
    end

    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day,
                                content: report.content.except("scheduled_drafts").merge("version" => 4))
    mail = mail_of(DailyReport.find(older.id)).message
    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each { |body| expect(body).not_to match(/scheduled drafts/i) }
  end

  # #99.
  it "names the option words that came up in a fifth listing in both parts, says nothing where none did, and renders a stored report of version 11" do
    report = stored_report
    render = lambda do |words, day|
      metadata = report.content["missing_metadata"].merge("option_words" => words)
      row = DailyReport.create!(day: day, period_start: now, period_end: now + 1.day, content: report.content.merge("missing_metadata" => metadata))
      mail_of(DailyReport.find(row.id)).message.then { |mail| [ mail.text_part.body.to_s, mail.html_part.decoded ] }
    end

    text, html = render.call({ "listings" => 5, "total" => 3, "items" => [ "Anime", "<b>Maid</b>" ] }, Date.new(2026, 12, 14))
    expect(text).to include(%(Since the last report, 3 option words the shop has no entry for reached 5 listings: "Anime", "<b>Maid</b>" and 1 more. http://www.example.com/admin/option_words))
    expect(html).to include("&lt;b&gt;Maid&lt;/b&gt;", %(<a href="http://www.example.com/admin/option_words">))
    expect(render.call({ "listings" => 5, "total" => 1, "items" => [ "Anime" ] }, Date.new(2026, 12, 15)).first).to include(%(1 option word the shop has no entry for reached 5 listings: "Anime".))
    expect(render.call({ "listings" => 5, "total" => 0, "items" => [] }, Date.new(2026, 12, 16))).to all(satisfy { |body| body.exclude?("option word") })

    older = DailyReport.create!(day: Date.new(2026, 12, 17), period_start: now, period_end: now + 1.day,
                                content: report.content.merge("version" => 11, "missing_metadata" => report.content["missing_metadata"].except("option_words")))
    mail = mail_of(DailyReport.find(older.id)).message
    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each { |body| expect(body).to match(/release date is assumed/).and(satisfy { |text| text.exclude?("option word") }) }
  end

  # #121: the line that was there, in the words Products filters by.
  it "says in words why products wait for the scheduled run's drafts, a side product whose turn has not come among them" do
    report = with_env("IMPORT_AUTOMATION" => "drafts") { stored_report }
    waiting = { "would_create" => 2, "by_reason" => { "draft_would_lack" => 1, "side_waited_out" => 2, "side_distance" => 3, "a_code_of_later" => 1 }, "next" => { "items" => [], "total" => 0 } }
    stored = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day,
                                 content: report.content.merge("scheduled_drafts" => report.content["scheduled_drafts"].merge("waiting" => waiting)))
    mail = mail_of(DailyReport.find(stored.id)).message

    [ mail.text_part.body.to_s, CGI.unescapeHTML(mail.html_part.body.to_s) ].each do |body|
      expect(body.squish).to include(
        "Would be created now: 2. Waiting: side product that waited 14 days, yours to decide: 2; the draft would lack something: 1; " \
        "side product, its turn has not come: 3; a code of later: 1."
      )
    end
    expect(mail_of(report).message.text_part.body.to_s).to include("Would be created now: 0.\n")
  end

  # #30.
  it "tells the stock the scheduled run keeps in both parts, and renders a stored report of version 6, which has none" do
    prepared = create(:prepared_product, title: "Messmer", state: "ready", supplier_product: create(:product, :published))
    run = ImportRun.create!(stage: "dry_run", status: "blocked", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 50.minutes, batch_limit: 10,
                            keeps_stock: true, stock_stop: "write_failed")
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, finished_at: now - 1.hour)
    ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "handsomecake.myshopify.com", lowers: true,
                                 cuts_to_zero: true, started_at: now - 1.hour, status: "unknown", finished_at: now - 50.minutes)

    report = with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true") { stored_report }
    expect(report.content["scheduled_stock"]).to include("on" => true, "today" => 0, "written" => { "lowered" => 0, "raised" => 0 })
    expect(report.content.dig("scheduled_stock", "in_doubt", "total")).to eq(1)
    mail = mail_of(report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to match(/stock by the scheduled run/i)
      expect(body).to include("at most 10 products a run and 40 a business day, a cut to 0 not counted", "Not done (1)", "Messmer",
                              "unknown: its process stopped during the write, look at the product", "Stock in doubt")
      expect(body).not_to include("handsomecake.myshopify.com")
    end

    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day,
                                content: report.content.except("scheduled_stock").merge("version" => 6))
    mail = mail_of(DailyReport.find(older.id)).message
    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each { |body| expect(body).not_to match(/stock by the scheduled run/i) }
  end

  # #30, part 2.
  it "tells what the scheduled run wrote of the prices in both parts, apart from the stock, and renders a stored report of version 16, which has none" do
    run = ImportRun.create!(stage: "dry_run", status: "blocked", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 50.minutes, batch_limit: 10, keeps_stock: true,
                            keeps_prices: true, price_stop: "write_differs")
    attempt = lambda do |title, status, ends: false, problems: [], place: nil|
      prepared = create(:prepared_product, title: title, state: "ready", supplier_product: create(:product, :published))
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: Imports::Automation::BY)
      preview, push = [ true, false ].map do |dry_run|
        prepared.shop_pushes.create!(dry_run: dry_run, status: dry_run ? "planned" : status, action: "maintain", started_by: Imports::Automation::BY, finished_at: now - 1.hour,
                                     steps: place ? [ { "name" => "warehouse_location", "status" => dry_run ? "planned" : place } ] : [], problems: dry_run ? [] : problems)
      end
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: preview, shop_push: push, shop_domain: "handsomecake.myshopify.com", lowers: false, prices_only: true, ends_discount: ends,
                                   started_at: now - 1.hour, status: status, finished_at: now - 50.minutes)
    end
    attempt.call("Messmer", "done")
    attempt.call("Ranni", "done", ends: true)
    attempt.call("Radahn", "done", place: "ok")
    attempt.call("Godrick", "failed", place: "refused", problems: [ { "code" => "stock_left", "detail" => "x", "blocks" => false } ])
    attempt.call("Malenia", "incomplete", problems: [ { "code" => "stock_left", "detail" => "x", "blocks" => false }, { "code" => "differs_after_write", "detail" => "x", "blocks" => false } ])

    report = with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION_PRICES" => "true") { stored_report }
    prices = report.content["scheduled_prices"]
    expect(prices).to include("on" => true, "written" => 3, "discounts_ended" => 1, "today" => 4)
    expect([ prices.dig("unfinished", "total"), prices.dig("in_doubt", "total") ]).to eq([ 2, 1 ])
    # Every run of the prices leaves the stock: that is no reason of a write that failed.
    expect(prices.dig("unfinished", "items").to_h { |item| [ item["title"], item["codes"] ] }).to eq("Malenia" => [ "differs_after_write" ], "Godrick" => [])
    # A warehouse location a person set is no "Released in China" of goods that arrived.
    expect(report.content.dig("scheduled_stock", "places")).to include("written" => a_hash_including("total" => 0), "failed" => a_hash_including("total" => 0))
    expect(report.content["scheduled_stock"]).to include("today" => 0, "written" => { "lowered" => 0, "raised" => 0 }, "unfinished" => a_hash_including("total" => 0), "in_doubt" => a_hash_including("total" => 0))
    both = ->(stored) { mail_of(stored).message.then { |mail| [ mail.text_part.body.to_s, CGI.unescapeHTML(mail.html_part.body.to_s) ] } }
    both.call(report).each do |body|
      expect(body).to match(/prices by the scheduled run/i)
      expect(body).to include("Written: 3, 1 of them ended a discount.", "Not done (2)", "Warehouse location written, as a person set it (1)", "Radahn", "Warehouse location not written (1)", "Godrick", "Malenia", "Prices in doubt, a person runs \"Check stock and prices\" (1)",
                              "discounts would end: 0; discounts would start or change: 0; to be compared with the shop: 0")
      expect(body).not_to include("handsomecake.myshopify.com", "Released in China", "stock left")
    end

    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day, content: report.content.except("scheduled_prices").merge("version" => 16))
    both.call(DailyReport.find(older.id)).each { |body| expect(body).not_to match(/prices by the scheduled run/i) }
  end

  # #168.
  it "tells what the scheduled run set to \"Released in China\" in both parts, apart from the stock, and renders a stored report of version 13" do
    run = ImportRun.create!(stage: "dry_run", status: "done", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 50.minutes, batch_limit: 10, keeps_stock: true)
    attempt = lambda do |title, step, status|
      prepared = create(:prepared_product, title: title, state: "ready", supplier_product: create(:product, :published))
      preview, push = [ true, false ].map do |dry_run|
        prepared.shop_pushes.create!(dry_run: dry_run, status: dry_run ? "planned" : status, action: "maintain", started_by: Imports::Automation::BY, finished_at: now - 1.hour,
                                     steps: [ { "name" => "warehouse_location", "status" => dry_run ? "planned" : step } ])
      end
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: preview, shop_push: push, shop_domain: "handsomecake.myshopify.com", lowers: false, place_only: true,
                                   started_at: now - 1.hour, status: status, finished_at: now - 50.minutes)
    end
    attempt.call("Messmer", "ok", "done")
    attempt.call("Malenia", "refused", "failed")

    report = with_env("IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_STOCK" => "true") { stored_report }
    stock = report.content["scheduled_stock"]
    expect(stock).to include("today" => 0, "written" => { "lowered" => 0, "raised" => 0 })
    expect([ stock.dig("unfinished", "total"), stock.dig("in_doubt", "total") ]).to eq([ 0, 0 ])
    expect(stock["places"]).to include("written" => a_hash_including("total" => 1), "failed" => a_hash_including("total" => 1), "given_up" => a_hash_including("total" => 0), "now" => { "due" => 0, "unread" => 0, "by_reason" => {} })
    both = ->(stored) { mail_of(stored).message.then { |mail| [ mail.text_part.body.to_s, CGI.unescapeHTML(mail.html_part.body.to_s) ] } }
    both.call(report).each do |body|
      expect(body).to include("Set to \"Released in China\", in stock at the supplier (1)", "Messmer", "\"Released in China\" not written, tried again on another day (1)", "Malenia")
      expect(body).not_to include("given up", "would be set to")
    end
    stock["places"]["now"] = { "due" => 0, "unread" => 0, "by_reason" => { "looked_at" => 2, "paused" => 1 } }
    waiting = DailyReport.create!(day: Date.new(2026, 12, 10), period_start: now, period_end: now + 1.day, content: report.content.merge("scheduled_stock" => stock))
    both.call(DailyReport.find(waiting.id)).each { |body| expect(body).to include("Would be set to \"Released in China\" now: 0; waiting: paused: 1; waits for you: 2.") }

    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day,
                                content: report.content.merge("version" => 13, "scheduled_stock" => stock.except("places")))
    both.call(DailyReport.find(older.id)).each { |body| expect(body).to match(/stock by the scheduled run/i).and(satisfy { |text| text.exclude?("Released in China") }) }
  end

  # #29.
  it "tells the scheduled activations in both parts, with the drafts due before the next report, and renders a stored report of version 7, which has none" do
    prepared = create(:prepared_product, title: "Messmer", state: "ready", eligibility: "eligible", supplier_product: create(:product, :published))
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7301", origin: "created", linked_by: Imports::Automation::BY, created_at: now - 3.days)
    run = ImportRun.create!(stage: "activate", status: "blocked", trigger: "scheduler", started_at: now - 1.hour, finished_at: now - 50.minutes, batch_limit: 10,
                            activate_stop: "write_failed", updated_at: now - 50.minutes)
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "activate", started_by: Imports::Automation::BY, finished_at: now - 1.hour)
    ScheduledActivation.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "handsomecake.myshopify.com", started_at: now - 1.hour,
                                status: "unknown", finished_at: now - 50.minutes)
    soon = create(:prepared_product, title: "Malenia", state: "ready", eligibility: "eligible", supplier_product: create(:product, :published))
    soon.create_shop_product!(shopify_product_id: "gid://shopify/Product/7302", origin: "created", linked_by: Imports::Automation::BY, created_at: now - 40.hours)
    soon.shop_pushes.create!(dry_run: false, status: "done", action: "create", started_by: Imports::Automation::BY, shopify_product_id: "gid://shopify/Product/7302",
                             product_status: "DRAFT", finished_at: now - 40.hours, created_at: now - 40.hours)

    report = with_env("IMPORT_AUTOMATION" => "activate") { stored_report }
    expect(report.content["scheduled_activations"]).to include("on" => true, "today" => 1)
    mail = mail_of(report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to match(/scheduled activations/i)
      expect(body).to include("once they are 48 hours old; at most 3 a run and 10 a business day", "Not done (1)", "Messmer",
                              "unknown: its process stopped during the write, look in the shop whether it is active",
                              "Due before the next report (1)", "Malenia", "from 13.12.2026 14:30", "The activations ended: write failed 1")
    end

    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day,
                                content: report.content.except("scheduled_activations").merge("version" => 7))
    mail = mail_of(DailyReport.find(older.id)).message
    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each { |body| expect(body).not_to match(/scheduled activations/i) }
  end

  it "writes a value that is not known as a dash, never as another value" do
    create(:prepared_product, import_key: "fnc:1", state: "review", created_at: now - 1.hour)

    text = mail_of(stored_report).message.text_part.body.to_s

    expect(text).to include("fnc:1 (review)", "Dry run: none yet.", "Not in the shop.", "New listings not taken in yet: – (IMPORT_AUTOMATION_SINCE is not set).")
    expect(text).to include("latest reading –")
  end

  it "uses neither raw nor html_safe in its templates" do
    sources = Rails.root.glob("app/views/daily_report_mailer/*").map { |path| File.read(path) }

    expect(sources.join).not_to match(/\braw\b|html_safe|<%==/)
  end

  # #114.
  it "tells how many listings first seen were older at the supplier, with the list of them, and renders a stored row of version 8 as before" do
    create_list(:product, 2, first_seen_at: now - 1.hour, first_picture_at: now - 2.hours)
    create(:product, first_seen_at: now - 1.hour, first_picture_at: now - 30.days)
    report = stored_report
    mail = mail_of(report).message

    text = mail.text_part.body.to_s
    address = text[/^Listings first seen: 3\nOf these, older at the supplier: 1, left to a person\. All such listings: (\S+)\nListings the supplier changed: 0/, 1]
    expect(URI(address).then { |uri| [ uri.path, Rack::Utils.parse_query(uri.query) ] }).to eq([ "/admin/products", { "flag" => "old_at_first_sight", "sort" => "first_seen" } ])
    expect(Admin::CatalogList.new(Rack::Utils.parse_query(URI(address).query))).to have_attributes(flag: "old_at_first_sight", sort: "first_seen", direction: "desc")
    html = Nokogiri::HTML5(mail.html_part.body.to_s)
    expect(html.css("table.rows td").first(4).map { |cell| cell.text.squish }).to eq(
      [ "Listings first seen", "3", "Of these, older at the supplier", "1: all such listings, left to a person" ]
    )
    expect(html.css("table.rows a").map { |link| link["href"] }).to eq([ address ])

    none = report.content["numbers"].merge("listings_old_at_first_sight" => 0)
    without = DailyReport.create!(day: Date.new(2026, 12, 12), period_start: now, period_end: now + 1.day, content: report.content.merge("numbers" => none))
    expect(mail_of(DailyReport.find(without.id)).message.text_part.body.to_s).to include("Of these, older at the supplier: 0\nListings the supplier changed")

    numbers = report.content["numbers"].except("listings_old_at_first_sight").merge("listings_first_seen" => 7)
    older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day, content: report.content.merge("version" => 8, "numbers" => numbers))
    mail = mail_of(DailyReport.find(older.id)).message
    expect(mail.text_part.body.to_s).to include("NUMBERS OF THE PERIOD\nListings first seen: 7\nListings the supplier changed: 0")
    expect(Nokogiri::HTML5(mail.html_part.body.to_s).css("table.rows td").first(2).map(&:text)).to eq([ "Listings first seen", "7" ])
    [ mail.text_part, mail.html_part ].each { |part| expect(part.body.to_s).not_to include("older at the supplier") }
  end

  # #121: the distance of side products, in sentences that say what is so and what to do.
  describe "the side products" do
    let(:directory) { Franchises::Directory.new }
    # A stage that creates drafts, with everything else a creation needs.
    let(:creating) do
      { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SHOP" => "handsomecake.myshopify.com", "IMPORT_AUTOMATION_SINCE" => "2000-01-01" }
    end
    let(:rule) { { "mains_between" => 3, "side_every_hours" => 24, "wait_days" => 14 } }

    def parts(report)
      mail = mail_of(report).message
      [ mail.text_part.body.to_s.squish, CGI.unescapeHTML(Nokogiri::HTML5(mail.html_part.body.to_s).text).squish ]
    end

    # A stored report whose section is the one given.
    def with_section(side, day: Date.new(2026, 12, 14))
      report = DailyReport.find_by(day: Date.new(2026, 12, 13)) || stored_report
      stored = DailyReport.create!(day: day, period_start: now, period_end: now + 1.day, content: report.content.merge("side_products" => side))
      DailyReport.find(stored.id)
    end

    it "says that side products are not spaced out while no franchise is main, where to change that, and no number" do
      create_list(:franchise, 3)
      report = with_env(creating) { stored_report }
      text, html = parts(report)

      sentence = "No franchise is marked as a main franchise, so the scheduled run does not space side products out. " \
                 "To change that, mark your main franchises on the page \"Franchises\"."
      expect(text).to include("SIDE PRODUCTS #{sentence} http://www.example.com/admin/franchises#sorting")
      expect(html).to include("Side products #{sentence} Open “Franchises”")
      [ text, html ].each { |body| expect(body).not_to match(/not sorted|waiting for (its|their) turn|yours to decide/) }
      expect(Nokogiri::HTML5(mail_of(report).message.html_part.body.to_s).css("a").map { |link| link["href"] }).to include("http://www.example.com/admin/franchises#sorting")
    end

    it "says how many wait for their turn and what the rule is, which waited out and are a person's, and how many franchises are not sorted" do
      item = { "id" => 1, "title" => "Example Statue", "state" => "ready", "hold" => nil, "listing_id" => 5, "waiting_since" => (now - 14.days - 1.hour).iso8601 }
      side = { "in_force" => true, "resting" => nil, "rule" => rule, "waiting" => 3, "franchises_not_sorted" => 4,
               "waited_out" => { "total" => 5, "since_last_report" => { "items" => [ item ], "total" => 2 } } }
      text, html = parts(with_section(side))

      waiting = "3 side products wait for their turn: the scheduled run creates a side product after 3 main products, or a day after the last side one. " \
                "Nothing to do: to send one earlier, push it yourself."
      waited = "5 side products waited 14 days and are yours to decide: the scheduled run no longer creates them. " \
               "Push each yourself, exclude it, or mark that product itself as a main product."
      unsorted = "4 franchises are not sorted and count as side. Sort them on the page \"Franchises\"."
      expect(text).to include(
        "SIDE PRODUCTS #{waiting} #{waited} http://www.example.com/admin/imports?draft=side_waited_out New since the last report (2): " \
        "* Example Statue (ready): waiting since 29.11.2026 05:30 <http://www.example.com/admin/products/5/preparation> and 1 more. " \
        "#{unsorted} http://www.example.com/admin/franchises#sorting"
      )
      expect(html).to include(
        "Side products #{waiting} #{waited} Open the list of these products New since the last report (2): Example Statue (ready): waiting since 29.11.2026 05:30 and 1 more. " \
        "#{unsorted} Open “Franchises”"
      )
    end

    it "writes one of each as one" do
      side = { "in_force" => true, "resting" => nil, "rule" => rule, "waiting" => 1, "franchises_not_sorted" => 1, "waited_out" => { "total" => 1, "since_last_report" => { "items" => [], "total" => 0 } } }
      parts(with_section(side)).each do |body|
        expect(body).to include(
          "1 side product waits for its turn: the scheduled run creates a side product after 3 main products, or a day after the last side one.",
          "1 side product waited 14 days and is yours to decide: the scheduled run no longer creates it. Push it yourself, exclude it, or mark the product itself as a main product.",
          "1 franchise is not sorted and counts as side. Sort it on the page \"Franchises\"."
        )
        expect(body).not_to include("Since the last report")
      end
    end

    it "says that nothing waits, and nothing of what there is none of" do
      side = { "in_force" => true, "resting" => nil, "rule" => rule.merge("side_every_hours" => 12), "waiting" => 0, "franchises_not_sorted" => 0,
               "waited_out" => { "total" => 0, "since_last_report" => { "items" => [], "total" => 0 } } }
      parts(with_section(side)).each do |body|
        expect(body).to include("No side product is waiting for its turn. The scheduled run creates a side product after 3 main products, or 12 hours after the last side one.")
        expect(body).not_to match(/yours to decide|not sorted|Since the last report/)
      end
    end

    it "names what waited out also while no franchise is main, and still no number of the franchises" do
      side = { "in_force" => false, "resting" => nil, "rule" => rule, "waiting" => 0, "franchises_not_sorted" => nil, "waited_out" => { "total" => 2, "since_last_report" => { "items" => [], "total" => 0 } } }
      parts(with_section(side)).each do |body|
        expect(body).to include("No franchise is marked as a main franchise", "2 side products waited 14 days and are yours to decide")
        expect(body).not_to include("not sorted")
      end
    end

    # A stage that creates drafts, and still no product is created: the page "Franchises" says why in the same words.
    describe "while the scheduled run creates no products by itself" do
      def content_section = stored_report.content["side_products"]

      # Three side products wait, a franchise is main, and another is not sorted.
      def resting_section(code)
        { "in_force" => true, "resting" => code, "rule" => rule, "waiting" => 3, "franchises_not_sorted" => 1, "waited_out" => { "total" => 0, "since_last_report" => { "items" => [], "total" => 0 } } }
      end

      {
        "shop_not_named" => [ "no shop is named for its writes", "An owner names the shop on the page \"Settings\", under \"Shop the scheduled run writes to\".",
                              "Open “Settings”", "http://www.example.com/admin/settings/IMPORT_AUTOMATION_SHOP" ],
        "stopped" => [ "an administrator stopped its writes", "An administrator can release the stop on the page \"Products\".",
                       "Open “Products”", "http://www.example.com/admin/imports#automation" ],
        "no_start_date" => [ "the first day of new listings is not set", "An owner sets the day on the page \"Settings\", under \"First day of new listings\".",
                             "Open “Settings”", "http://www.example.com/admin/settings/IMPORT_AUTOMATION_SINCE" ]
      }.each do |code, (why, advice, label, address)|
        it "says so and what to do, and not that side products are created or that there is nothing to do (#{code})" do
          report = with_section(resting_section(code))
          text, html = parts(report)

          sentence = "The scheduled run creates no products by itself at the moment (#{why}), so no side product goes out. #{advice} To send a product now, push it yourself."
          unsorted = "1 franchise is not sorted and counts as side."
          expect(text).to include("SIDE PRODUCTS #{sentence} #{address} #{unsorted}")
          expect(html).to include("Side products #{sentence} #{label} #{unsorted}")
          [ text, html ].each { |body| expect(body).not_to match(/Nothing to do|the scheduled run creates a side product/i) }
          expect(Nokogiri::HTML5(mail_of(report).message.html_part.body.to_s).css("a").map { |link| link["href"] }).to include(address)
        end
      end

      it "says both where no franchise is main either" do
        parts(with_section(resting_section("stopped").merge("in_force" => false, "franchises_not_sorted" => nil))).each do |body|
          expect(body).to match(/an administrator stopped its writes.*No franchise is marked as a main franchise/)
        end
      end

      it "names the two settings as the settings page does" do
        sentences = described_class._helpers.instance_method(:report_side_resting).owner::REPORT_SIDE_RESTING
        %w[shop_not_named no_start_date].each do |code|
          advice, _page, key = sentences.fetch(code)
          expect(advice).to include("\"#{FeedSettings::Registry[key].label}\"")
        end
        expect(sentences.keys).to match_array(Imports::Automation::DraftCheck::RESTING.keys - [ "stage" ])
      end

      it "is what a stop in force makes of the report" do
        directory.set_standing(create(:franchise), "main", by: "owner@example.com")
        with_env(creating) do
          AutomationStop.stop!(by: "owner@example.com")
          expect(content_section["resting"]).to eq("stopped")
        end
      end
    end

    # Nothing waits for a turn where the run creates nothing by itself, and no franchise needs sorting for it.
    it "has no section in a stage that creates no drafts, but for what waited out" do
      quiet = { "in_force" => true, "resting" => "stage", "rule" => rule, "waiting" => 2, "franchises_not_sorted" => 2, "waited_out" => { "total" => 0, "since_last_report" => { "items" => [], "total" => 0 } } }
      # As the content is built in a stage that creates none, and with a section that says so.
      parts(stored_report).each { |body| expect(body).not_to match(/side products/i) }
      parts(with_section(quiet)).each { |body| expect(body).not_to match(/side products/i) }

      waited = quiet.merge("waited_out" => { "total" => 1, "since_last_report" => { "items" => [], "total" => 0 } })
      text, html = parts(with_section(waited, day: Date.new(2026, 12, 15)))
      expect(text).to include("SIDE PRODUCTS 1 side product waited 14 days and is yours to decide")
      expect(html).to include("Side products 1 side product waited 14 days and is yours to decide")
      # The same while no franchise is main.
      without_main = parts(with_section(waited.merge("in_force" => false, "franchises_not_sorted" => nil), day: Date.new(2026, 12, 16)))
      [ text, html, *without_main ].each { |body| expect(body).not_to match(/for (its|their) turn|main franchise|not sorted|creates no products/) }
    end

    it "renders a stored report of version 10, which has no such section" do
      report = with_env("IMPORT_AUTOMATION" => "drafts") { stored_report }
      expect(parts(report)).to all(match(/side products/i))
      older = DailyReport.create!(day: Date.new(2026, 12, 14), period_start: now, period_end: now + 1.day, content: report.content.except("side_products").merge("version" => 10))

      parts(DailyReport.find(older.id)).each { |body| expect(body).not_to match(/side products/i) }
    end
  end

  # #76.
  it "tells the changes of owner switches in both parts, a personal one without values, and renders stored reports of versions 4 and 5" do
    owner = create_owner(email: "owner@example.com")
    confirmed_save("IMPORT_AI_ENABLED", "true", owner: owner)
    confirmed_save("SCRAPER_CONTACT", "contact@example.com", owner: owner)
    SettingChange.update_all(created_at: now - 1.hour)
    report = stored_report
    expect(report.content["version"]).to eq(17)
    mail = mail_of(report).message

    [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each do |body|
      expect(body).to match(/settings/i)
      expect(body).to include("Owner switches changed (2)", "IMPORT_AI_ENABLED (Model work in the preparation) saved at 13.12.2026 05:30: false (default) → true (page)")
      expect(body).to match(/SCRAPER_CONTACT \([^)]*\) saved at 13\.12\.2026 05:30: changed/)
      expect(body).not_to include("contact@example.com")
    end

    [ 4, 5 ].each_with_index do |version, index|
      older = DailyReport.create!(day: Date.new(2026, 12, 14) + index, period_start: now, period_end: now + 1.day,
                                  content: report.content.except("settings").merge("version" => version))
      mail = mail_of(DailyReport.find(older.id)).message
      [ mail.text_part.body.to_s, mail.html_part.body.to_s ].each { |body| expect(body).not_to include("Owner switches changed") }
    end
  end
end
