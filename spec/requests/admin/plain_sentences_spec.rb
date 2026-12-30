require "rails_helper"

# The sentences of the preparation and of the pushes on the product's page
# (#118): what one sends a person to is there, in every state it is shown
# in, and the stored text stays one click away. What the sentences say:
# spec/services/plain_words/plain_sentences_spec.rb.
RSpec.describe "Admin plain sentences", type: :request do
  include ShopifyHelpers
  include SuccessorHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }
  let(:listing) do
    supplier_listing(
      supplier: create(:fnc_supplier), original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer the Impaler",
      studio: "Dragon Studio", scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { variant_key: "a", name: "Regular" }, { variant_key: "b", name: "Deluxe", full_price: BigDecimal("1200.00") } ]
    )
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    store_shop_values(editions: %w[Regular Deluxe], colours: %w[Blue])
    sign_in_admin(admin)
  end

  def document = Nokogiri::HTML(response.body)
  def page_of(prepared) = get(admin_product_preparation_path(prepared.supplier_product)).then { document }

  # What a person can press, open, fill in or find by its name on the page.
  def named(html)
    controls = html.css("button, summary, a, h2, h3, label, th, legend, [role='tab']").map { |node| node.text.squish.delete_suffix("…") }
    # A heading's own words, without the badge in it.
    controls + html.css("h2, h3, h4").map { |node| node.xpath("text()").text.squish } + html.css("input[type='submit']").map { |node| node["value"] } + html.css("[aria-label]").map { |node| node["aria-label"] }
  end

  # What stands in quotation marks in what to do, less what is somewhere else
  # by its own words: an entry of the shop, a status in Shopify, another page.
  ELSEWHERE = [
    /"Re-fetch details" on the tab "Supplier data"/, /Create (?:it|them|the edition "[^"]+") in Shopify/, /on the page "[^"]+"/, /on that product's page/, /on the page of that product/, /set it to "Draft" in Shopify/, /under "Settings"/,
    # What is there once the dry run named before it is done (spec/requests/admin/plain_sentences_end_spec.rb).
    /If it finds something to write, press "[^"]+" and confirm/, /If nothing is in the way, click "Push & activate" again/
  ].freeze

  def targets(todo) = ELSEWHERE.reduce(todo) { |text, elsewhere| text.gsub(elsewhere, "") }.scan(/"([^"]+)"/).flatten

  def stand(prepared, entries, **changes)
    prepared.update_columns(state: "review", review_reasons: entries, **changes)
    prepared.reload
  end

  def entry(code, detail, step = "variants") = { "code" => code, "detail" => detail, "step" => step }

  it "sends to buttons, fields and sections that are on the page, for every reason a product waits for" do
    prepared = prepare(listing).prepared
    # A listing that may be a product of the shop, and an image to decide about, have a state of their own below.
    apart = %w[successor_undecided no_approved_image images_need_review version_lines_missing version_lines_outdated translation_incomplete]
    waiting = PlainWordsExamples::REASONS.except(*apart, *%w[supplier_delisted joined manual_exclusion])
    stand(prepared, waiting.flat_map { |code, texts| texts.map { |text| entry(code, text) } })

    html = page_of(prepared)
    there = named(html)
    shown = html.css("#open-points [data-point]")
    expect(shown.map { |point| point["data-point"] }).to match_array(waiting.keys)
    shown.each do |point|
      point.css("[data-todo]").each do |todo|
        expect(targets(todo.text) - there).to eq([]), "#{point['data-point']}: #{todo.text}"
      end
      # The way to it: a link of the page itself, or another page of the app.
      point.css("a[href^='#']").each { |link| expect(html.at_css(link["href"])).to be_present, "#{point['data-point']}: #{link['href']}" }
      expect(point.at_css("details").text).to include(point["data-point"], waiting[point["data-point"]].first.squish)
    end
  end

  # What the pages of these states have beside the fields every product has.
  def expect_point(prepared, code, *targets_wanted)
    html = page_of(prepared)
    point = html.at_css("#open-points [data-point='#{code}']")
    expect(point).to be_present, code
    todos = point.css("[data-todo]").map(&:text)
    expect(todos.flat_map { |todo| targets(todo) }).to include(*targets_wanted)
    expect(todos.flat_map { |todo| targets(todo) } - named(html)).to eq([]), "#{code}: #{todos}"
  end

  it "sends to \"Approve\" and \"Leave out\" where an image waits, and to \"Approve\" only where one can be approved" do
    stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "censored_genitals", "Hard to say." ]))
    expect_point(prepare(listing).prepared, "images_need_review", "Approve", "Leave out", "Gallery")
  end

  it "does not name \"Approve\" where every image was excluded" do
    prepared = prepare(listing).prepared
    prepared.images.update_all(status: "excluded", reviewed_status: "excluded")
    stand(prepared, [ entry("no_approved_image", "None of the 2 images is approved.", "image_review") ])

    expect_point(prepared, "no_approved_image", "Exclude from the import", "More")
    expect(document.at_css("[data-point='no_approved_image']").css("[data-says], [data-todo]").text).not_to include("Approve\"")
  end

  it "sends to the panel of the letters where a letter lacks its words" do
    product = supplier_listing(
      supplier: listing.supplier, original_title: "Some Studio 1:6 Pair", franchise: "Elden Ring", character: "Pair", studio: "Some Studio", scale: "1:6",
      variants: [ "A: Tokomaki", "B" ].each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value } } }
    )
    store_shop_values(editions: %w[Regular Deluxe A B], colours: %w[Blue])
    prepared = prepare(product).prepared
    codes = %w[version_lines_missing version_lines_outdated translation_incomplete]
    stand(prepared, codes.flat_map { |code| PlainWordsExamples::REASONS.fetch(code).map { |text| entry(code, text) } })

    expect_point(prepared, "version_lines_missing", "What the letters stand for")
    expect_point(prepared, "translation_incomplete", "What the letters stand for", "Finish review")
    # The box stands at a line a person wrote before the letter changed (spec/requests/admin/version_lines_spec.rb).
    expect(document.at_css("[data-point='version_lines_outdated'] [data-todo]").text).to eq("Tick \"Still right\" under \"What the letters stand for\", or change the line. Then press \"Save lines\".")
  end

  it "sends to the panel of a listing that may be in the shop already" do
    old = closed_preorder(supplier: listing.supplier)
    prepared = prepare(listing).prepared
    SuccessorCandidate.create!(prepared_product: old, successor: prepared)
    stand(prepared, [ entry("successor_undecided", PlainWordsExamples::REASONS["successor_undecided"].first, "successor") ])

    expect_point(prepared, "successor_undecided", "The same statue: join", "Another statue", "A successor listing")
  end

  it "names the variant and the entry of the real preparation, with what to do" do
    product = supplier_listing(
      supplier: listing.supplier, original_title: "Elden Ring Ranni 1/6 Scale Statue", franchise: "Elden Ring", character: "Ranni", studio: "Dragon Studio", scale: "1:6",
      variants: [ { variant_key: "c", name: "Regular" }, { variant_key: "d", name: "Tokomaki" } ]
    )
    prepared = prepare(product, model: false).prepared
    prepared.variants.order(:id).last.update_columns(edition: nil)
    stand(prepared, [ entry("variant_values_missing", "\"Tokomaki\" has no edition, which other variants have.", "variant_values") ])

    point = page_of(prepared).at_css("#open-points [data-point='variant_values_missing']")
    expect(point.at_css("[data-says]").text).to eq("\"Tokomaki\" has no edition, but other variants have one.")
    expect(point.at_css("[data-todo]").text).to eq("Choose its edition under \"Variants & pricing\".")
    expect(point.at_css("a")["href"]).to eq("#shop-entries")
  end

  it "has the button on the tab \"Supplier data\" that sentences send to" do
    prepared = prepare(listing).prepared
    expect(page_of(prepared).css("[role='tab'], nav a").map { |node| node.text.squish }).to include("Supplier data")
    get admin_product_path(listing)
    expect(named(document)).to include("Re-fetch details")
  end

  describe "the section \"Shop\"" do
    around { |example| with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { example.run } }

    def problems(codes, blocks:) = codes.flat_map { |code| PlainWordsExamples::PUSHES.fetch(code).map { |text| { "code" => code, "detail" => text, "blocks" => blocks } } }

    # A dry run that found all of these, on the product's page.
    def blocked(prepared, codes, blocks: true, action: nil)
      prepared.shop_pushes.create!(dry_run: true, status: blocks ? "blocked" : "planned", action: action, started_by: admin.email, finished_at: Time.current, problems: problems(codes, blocks: blocks))
      page_of(prepared)
    end

    def expect_targets(html, codes)
      there = named(html)
      shown = html.css("#latest-push [data-problem]")
      expect(shown.map { |node| node["data-problem"] }).to match_array(codes)
      shown.each do |node|
        said = PlainWords::Pushes.call(problems([ node["data-problem"] ], blocks: true), push: @prepared.shop_pushes.order(:id).last).first
        expect(node.text.squish).to include(said.label, *said.sentences.map(&:says))
        said.sentences.filter_map(&:todo).each do |todo|
          expect(node.text.squish).to include(todo)
          expect(targets(todo) - there).to eq([]), "#{node['data-problem']}: #{todo}"
        end
      end
      expect(html.css("#latest-push details").text).to include(*codes)
    end

    MATCHES = %w[sku_in_shop title_in_shop similar_in_shop similar_beside_link].freeze
    ACTIVATION = %w[nothing_to_activate not_created_by_import not_a_draft draft_incomplete draft_differs images_not_ready].freeze
    STOCK = %w[plan_blocked values_left stock_left prices_wait cost_kept place_kept stock_not_taken_over stock_location_changed stock_item_missing stock_not_at_location refill_waits successor_proposed supplier_unknown price_kept
               discount_variant_missing compare_at_in_shop discount_not_below_price discount_changed_in_shop discount_unanswered still_in_instalment_plan stock_changed_meanwhile warehouse_location_changed_meanwhile stock_not_recorded
               nothing_to_maintain variant_not_in_shop differs_after_write shop_product_missing].freeze

    it "sends to what is on the page for a product that is not in the shop" do
      @prepared = prepare(listing).prepared
      codes = PlainWordsExamples::PUSHES.keys - MATCHES - ACTIVATION - STOCK - %w[on_hold stock_only]

      expect_targets(blocked(@prepared, codes), codes)
    end

    it "sends to what is on the page for a draft the app created" do
      @prepared = prepare(listing).prepared
      @prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: "owner@example.com")
      codes = ACTIVATION - %w[nothing_to_activate not_created_by_import]
      @prepared.shop_pushes.create!(dry_run: false, status: "done", action: "create", started_by: admin.email, finished_at: 1.minute.ago, product_status: "DRAFT", shopify_product_id: "gid://shopify/Product/7001")

      expect_targets(blocked(@prepared, codes, action: "activate"), codes)
    end

    it "sends to what is on the page for a product the shop had" do
      @prepared = prepare(listing).prepared
      @prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "existing", linked_by: "owner@example.com")
      @prepared.variants.each_with_index do |variant, index|
        @prepared.shop_product.shop_variants.create!(
          prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{800 + index}", inventory_item_id: "gid://shopify/InventoryItem/#{900 + index}", basis: "paired", sku: variant.sku
        )
      end
      codes = STOCK - %w[successor_proposed nothing_to_maintain]

      expect_targets(blocked(@prepared, codes, blocks: false, action: "maintain"), codes)
    end

    it "sends a paused product to \"Release\"" do
      @prepared = prepare(listing).prepared
      Imports::Decisions.new(@prepared, by: admin.email).pause("Waiting.")

      expect_targets(blocked(@prepared, %w[on_hold]), %w[on_hold])
    end

    it "shows a dry run that is blocked in plain words, with one way to settle it and the stored text folded" do
      @prepared = prepare(listing).prepared
      html = blocked(@prepared, %w[edition_not_in_shop franchise_not_in_shop])

      edition = html.at_css("#latest-push [data-problem='edition_not_in_shop']")
      expect(edition.at_css("[data-says]").text).to eq("The shop has no editions \"Regular A\" and \"Regular B\".")
      expect(edition.at_css("[data-todo]").text.squish).to start_with("Create them in Shopify with exactly these names, then press \"Read the shop's entries again\".")
      expect(edition.text).not_to include("edition_not_in_shop")
      expect(html.at_css("#latest-push details").text).to include("The shop has no edition \"Regular A\" (edition).")
    end
  end
end
