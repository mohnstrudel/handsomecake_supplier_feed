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
      expect(body).to include("stops, because model work is switched off (IMPORT_AI_ENABLED)")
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

  it "says that there were no problems when the daily jobs were finished" do
    DailyJobRun.create!(day: Date.new(2026, 12, 13), job: "listings", status: "done", due_at: now - 3.hours, attempts: 1, started_at: now - 3.hours, finished_at: now - 2.hours)

    text = mail_of(stored_report).message.text_part.body.to_s

    expect(text).to include("None in the period.")
    expect(text).not_to include("Daily jobs")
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
end
