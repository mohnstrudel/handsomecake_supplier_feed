require "rails_helper"

# The lines of the letters of a product the shop has, on its page (owner,
# 2026-12-23, #117: "the app shows the finished text per product, and a
# person releases it. Nothing in the shop changes by itself."): the panel,
# the release, the page that confirms the write, and the job behind it.
RSpec.describe "Admin release of version lines", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:configured) do
    { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true",
      "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }
  end
  let(:values) { [ "A: Tokomaki", "B: Sufolaki" ] }
  let(:listing) do
    supplier_listing(
      supplier: create(:fnc_supplier), original_title: "【PRE-ORDER】Dragon Studio 1:6 Pair", franchise: "Elden Ring", character: "Pair", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2,
      variants: values.map { |value| { variant_key: value[0].downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
  end
  let(:prepared) { Imports::Intake.linked(listing) }
  let(:own) { "<p>Our own <b>words</b> &lt;script&gt;.</p>" }

  attr_reader :shop

  around { |example| with_env(configured) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B])
    stub_openai_pipeline
    prepare(listing)
    @shop = WritableShop.new(self)
    %w[A B].each { |edition| shop.entries << { "id" => "gid://shopify/Metaobject/#{edition.ord}", "handle" => edition.downcase, "displayName" => edition, "type" => "edition" } }
    Shopify::ReferenceSync.call(client: shopify_client)
    Shopify::Push.new(by: admin.email, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true, sleeper: ->(_) { }).call(prepared).then { |push| raise push.problems.inspect if shop.products.empty? }
    # Created before the app wrote lines: its creation says nothing of them.
    prepared.shop_pushes.update_all(steps: [])
    shop.product["descriptionHtml"] = own
    %w[de fr].each { |locale| shop.translations[shop.product["id"]][locale]["body_html"] = "<p>#{locale}</p>" }
    shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
    shop.mutations.clear
    prepare(prepared.reload)
    sign_in_admin(admin)
  end

  def tab = admin_product_preparation_path(listing)
  def path(action) = "#{tab}/version_lines/#{action}"
  def page = Nokogiri::HTML(response.body)
  def panel = page.at_css("section#version-lines #version-lines-release")
  def buttons = panel.css("button").map(&:text)
  def shown = panel.at_css("input[name='shown']")["value"]
  def release!
    get tab
    patch path("release"), params: { shown: shown }
    get tab
  end

  it "shows the text that would be added, in each language, and releases exactly that" do
    get tab
    expect(panel.css("li").map(&:text)).to eq([ "A: Tokomaki", "B: Sufolaki" ] * 3)
    expect(panel.css(".field-label").map(&:text)).to eq(%w[English German French])
    expect(panel.text.squish).to include("Not released: no push sends these lines.", "Nothing there is replaced.")
    expect(buttons).to eq([ "Release these lines" ])

    release!

    expect(panel.text).to include("Released by anna@example.com. A push from this page adds them")
    expect(buttons).to eq([ "Take the release back" ])
    expect(shop.mutations).to be_empty
    patch path("withdraw")
    expect(prepared.reload.version_lines_release).to be_nil
  end

  it "refuses a page that showed other lines, and no digest at all" do
    [ { shown: "other" }, {} ].each do |params|
      patch path("release"), params: params
      expect(response).to redirect_to("#{tab}#version-lines")
      follow_redirect!
      expect(page.at_css("[role='alert']").text).to include("The lines changed after the page was loaded.")
      expect(prepared.reload.version_lines_release).to be_nil
    end
  end

  it "shows the whole text of every language on the page that confirms, as text, and writes that and nothing else" do
    release!
    perform_enqueued_jobs(only: ShopPreviewJob)
    unless (preview = ShopPush.recent.first).steps.any? { |step| step["name"] == "version_lines" }
      post "/admin/products/#{listing.id}/shop/preview"
      perform_enqueued_jobs(only: ShopPreviewJob)
      preview = ShopPush.recent.first
    end
    get "/admin/products/#{listing.id}/shop/push?preview=#{preview.id}"

    texts = page.css(".sends details")
    expect(texts.map { |entry| entry["open"] }).to all(eq(""))
    expect(texts.map { |entry| entry.at_css("summary").text.squish }).to eq([ "The whole English text afterwards", "The whole German text afterwards", "The whole French text afterwards" ])
    expect(texts.first.at_css("div").text).to eq("Our own words <script>.\nVersions\nA: Tokomaki\nB: Sufolaki")
    expect(page.text.squish).to include("The lines of the letters you released are added behind its description, once")
    expect(shop.mutations).to be_empty

    post "/admin/products/#{listing.id}/shop/push", params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP }
    perform_enqueued_jobs(only: ShopPushJob)

    expect(shop.mutations.map(&:first)).to eq(%w[UpdateProduct RegisterTranslations])
    expect(shop.product["descriptionHtml"]).to start_with(own).and end_with("<li>B: Sufolaki</li>\n</ul>")
    expect(ShopPush.recent.first).to have_attributes(status: "done", dry_run: false)
  end

  def preview!
    perform_enqueued_jobs(only: ShopPreviewJob)
    post "/admin/products/#{listing.id}/shop/preview"
    perform_enqueued_jobs(only: ShopPreviewJob)
    get tab
  end

  it "shows the whole text unfolded beside \"Complete & activate\", whose click is the confirmation, and that the lines are there afterwards" do
    release!
    preview!

    beside = page.at_css("form#push-and-activate #chain-released-texts, #shop-action form #chain-released-texts")
    expect(beside.text.squish).to include("This also adds the lines of the letters you released", "English, added at the end:", "The whole English text afterwards")
    expect(beside.css("details").map { |entry| entry["open"] }).to eq([ "" ] * 3)

    preview = ShopPush.recent.first
    post "/admin/products/#{listing.id}/shop/push", params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP }
    perform_enqueued_jobs(only: ShopPushJob)
    get tab
    expect(panel.text).to include("Released by anna@example.com. The shop's description has these lines.")
    expect(panel.text).not_to include("adds them")
  end

  it "says in the panel why a push adds nothing, as the last reading found it" do
    shop.product["descriptionHtml"] = "<p>&nbsp;</p>"
    release!
    preview!
    expect(panel.text.squish).to include("but a push does not add them. The lines of the letters are not added, because the shop's description has only empty code and no words.")

    shop.product["descriptionHtml"] = "<p>Version A has a lamp.</p>"
    preview!
    expect(panel.text.squish).to include("The shop's description says something about the versions already. The app leaves it as it is. If it does not say what each letter stands for, change it in Shopify.")
    expect(panel.text).not_to include("This is added at the end")
    expect(panel.text).not_to include("A push from this page adds them")
  end

  it "says that lines were sent and not seen since, and that another product was linked" do
    release!
    record = prepared.reload.version_lines_release
    # Stopped after the block was written down as sent, before any answer.
    prepared.update_columns(version_lines_release: record.merge("done" => { "en" => "sent" }))
    get tab
    expect(panel.text).to include("The app sent them to the shop, but has not seen them there since. Press \"Read the shop (dry run)\".")
    expect(panel.text).not_to include("adds them")

    prepared.update_columns(version_lines_release: record.merge("shop_product" => "gid://shopify/Product/1"))
    get tab
    expect(panel.text).to include("linked to another product of the shop after anna@example.com released the lines")
    expect(panel.text).not_to include("The lines changed")
    expect(buttons).to include("Release these lines")
  end

  it "has none of it for a product taken in for its stock alone" do
    prepared.update_columns(hold: "stock_only")
    get tab

    expect(panel).to be_nil
    patch path("release"), params: { shown: Imports::VersionLineRelease.new(prepared.reload).digest }
    patch path("photos")
    expect(prepared.reload).to have_attributes(version_lines_release: nil, version_photos_asked_at: nil)
  end

  describe "an open letter" do
    let(:values) { %w[A B] }

    before do
      PreparedVersionLine.delete_all
      prepared.steps.find_by!(name: "version_lines").update!(result: {}, input_fingerprint: "a" * 64)
      AiResult.where(purpose: "version_lines").delete_all
      prepare(prepared.reload)
      openai_requests.clear
    end

    it "offers one paid question about the photos, says what it costs, and asks it in the job" do
      get tab
      expect(panel.text.squish).to include("There is no line for A and B yet. Write it first.", "It costs money, within your budgets.")
      expect(buttons).to eq([ "Ask the photos" ])
      expect(openai_requests).to be_empty

      patch path("photos")
      expect(openai_requests).to be_empty
      patch path("photos")
      expect(ProductPreparationJob).to have_been_enqueued.exactly(:once)
      expect(prepared.decisions.where(action: "ask_version_photos").count).to eq(1)
    end

    it "offers and asks nothing while model work is off" do
      with_env(configured.merge("IMPORT_AI_ENABLED" => "false")) do
        get tab
        expect(buttons).to be_empty
        patch path("photos")
      end

      expect(prepared.reload.version_photos_asked_at).to be_nil
      expect(ProductPreparationJob).not_to have_been_enqueued
    end
  end
end
