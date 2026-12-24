require "rails_helper"

# A sentence beside the state it is about, and what it says done with the
# page's own buttons (#118, review): the sentence is true of the product as
# it is, and doing what it says ends the wait. That each target is on the
# page: plain_sentences_spec.rb.
RSpec.describe "Admin plain sentences, done as they say", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  EDITIONS = [ "A", "B", "C", "Combo", "Regular", "Regular A", "Regular B", "Deluxe", "Exclusive" ].freeze

  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:supplier) { create(:fnc_supplier) }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true" } }
  let(:model_work) { { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY } }

  attr_reader :shop

  around { |example| with_env(configured.merge(model_work)) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    store_shop_values(editions: EDITIONS, colours: %w[Blue Red])
    sign_in_admin(admin)
    # A run a button queues opens the images of the specs, as #prepare does.
    allow(Imports::Pipeline).to receive(:new).and_wrap_original { |original, *args, **options| original.call(*args, **{ workspaces: import_workspaces }.merge(options)) }
  end

  def product(values = %w[Regular], **changes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio",
      scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day",
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("609") } }, **changes
    )
  end

  # The shop, with its entries read from it.
  def open_shop(products: [])
    @shop = WritableShop.new(self, products: products)
    Shopify::ReferenceSync.call(client: shopify_client)
  end

  # One document per answer, so that a button and its form are of the same one.
  def html = (@documents ||= {}.compare_by_identity)[response] ||= Nokogiri::HTML(response.body)
  def flash_text = (html.at_css("[role='alert']") || html.at_css("[role='status']"))&.text&.squish
  def visit(prepared) = get(admin_product_preparation_path(prepared.supplier_product))
  def open_codes(prepared) = prepared.reload.open_review_reasons.map { |entry| entry["code"] }
  def variant_named(prepared, name) = prepared.variants.reload.detect { |variant| variant.supplier_variant.name == name }

  # What the page says about a code, among the open points or at the latest push.
  def said(code)
    node = html.at_css("#open-points [data-point='#{code}']") || html.at_css("#latest-push [data-problem='#{code}']") or return nil
    parts = node.css("[data-says], [data-todo]")
    # A note of a push is one text, its name first.
    (parts.any? ? parts.map(&:text).join(" ") : node.text).squish
  end

  # Presses the button with these words on the page, sends its form with
  # what is typed in, and lets the jobs it queued run.
  def press(words, within: "body", **typed)
    button = html.at_css(within).css("button, input[type='submit']").detect { |node| (node["value"].presence || node.text).squish == words || node.text.squish == words } or raise "No button \"#{words}\" on the page"
    raise "The button \"#{words}\" is disabled" if button["disabled"]

    form = button["form"] ? html.at_css("##{button['form']}") : button.ancestors("form").first
    fields = html.css("input[type='hidden'], input[type='text']").select { |input| input["name"] && (input["form"] ? input["form"] == form["id"] : input.ancestors("form").first == form) }.to_h { |input| [ input["name"], input["value"] ] }
    fields[button["name"]] = button["value"] if button["name"].present?
    public_send((fields.delete("_method") || form["method"] || "post").downcase, form["action"], params: Rack::Utils.parse_nested_query(fields.to_query).deep_merge(typed.deep_stringify_keys))
    @flash = response.redirect? ? get(response.location).then { flash_text } : flash_text
    jobs = shop ? [ ProductPreparationJob, ShopPreviewJob, ShopPushJob ] : [ ProductPreparationJob ]
    3.times { perform_enqueued_jobs(only: jobs) }
  end

  def follow(words)
    link = html.css("a").detect { |node| node.text.squish == words } or raise "No link \"#{words}\" on the page"
    get link["href"]
  end

  def save(prepared, **fields)
    patch admin_product_preparation_path(prepared.supplier_product), params: { prepared: fields }
    perform_enqueued_jobs(only: ProductPreparationJob)
    visit(prepared)
  end

  def save_variant(prepared, variant, **fields)
    patch variant_admin_product_preparation_path(prepared.supplier_product, variant_id: variant.id), params: { variant: fields }
    perform_enqueued_jobs(only: ProductPreparationJob)
    visit(prepared)
  end

  def look(prepared, words)
    visit(prepared)
    press(words)
    visit(prepared)
  end
  def look_for_stock(prepared) = look(prepared, "Check stock and prices (dry run)")

  # The write a good dry run offers, confirmed on its page.
  def write(prepared, words, confirm: "Write to #{ShopifyHelpers::SHOP}")
    visit(prepared)
    follow(words)
    press(confirm)
    visit(prepared)
  end
  def write_stock(prepared) = write(prepared, "Write the stock and prices…")

  WRITE_THE_STOCK = "Press \"Check stock and prices (dry run)\". If it finds something to write, press \"Write the stock and prices…\" and confirm.".freeze

  describe "the variants" do
    it "names the one without an edition, and not the ones that have theirs (M3)" do
      prepared = prepare(product([ "Regular", "Deluxe", "C" ])).prepared
      expect(prepared.variants.map { |variant| [ variant.supplier_variant.name, variant.edition ] }).to eq([ [ "Regular", "Regular" ], [ "Deluxe", "Deluxe" ], [ "C", nil ] ])
      visit(prepared)
      expect(said("variant_values_missing")).to eq("\"C\" has no edition, but other variants have one. Choose its edition under \"Variants & pricing\".")

      save_variant(prepared, variant_named(prepared, "C"), edition: "Exclusive")

      expect(open_codes(prepared)).to eq([])
    end

    it "names a variant in full whose name has inch marks or a full stop (M3, S7)" do
      prepared = prepare(product([ "Regular", "Deluxe", "18\" Ver. B" ])).prepared
      visit(prepared)
      expect(said("variant_values_missing")).to eq("\"18\" Ver. B\" has no edition, but other variants have one. Choose its edition under \"Variants & pricing\".")

      save_variant(prepared, variant_named(prepared, "18\" Ver. B"), edition: "Exclusive")

      expect(open_codes(prepared)).to eq([])
    end
  end

  describe "the texts" do
    let(:short) { { "heading" => "Titel", "paragraph" => "Ein Text.", "features" => [] } }

    def untranslated
      stub_openai_pipeline("translation" => openai_http(openai_answer(AiHelpers::SAMPLE_TRANSLATION.merge("de" => short))))
      prepare(product).prepared.tap { |prepared| visit(prepared) }
    end

    it "says that there is no German text where the translation lacked a part, and ends with one (M1)" do
      prepared = untranslated
      expect(prepared.translations.keys).to eq(%w[fr])
      expect(said("translation_incomplete")).to eq(
        "There is no German text: the AI's translation was not complete. Write it under \"Descriptions\" and save. If customers may read the English text there, press \"Finish review\"."
      )

      save(prepared, translations: { de: { heading: "Messmer", paragraph: "Ein Text.", features: "LED" } })

      expect(open_codes(prepared)).to eq([])
      expect(prepared.translations["de"]).to include("heading" => "Messmer")
    end

    it "sells without the German text once the review is finished, as it says (M1)" do
      prepared = untranslated
      press("Finish review")
      visit(prepared)

      expect(prepared.reload).to have_attributes(state: "ready")
      expect(prepared.translations.keys).to eq(%w[fr])
    end

    it "corrects an amount of money first, and accepts it only where it is no price (S6)" do
      stub_openai_pipeline("product_copy" => openai_http(openai_answer(AiHelpers::SAMPLE_COPY.merge("paragraph" => [ *Array.new(59, "word"), "for $400." ].join(" ")))))
      prepared = prepare(product).prepared
      visit(prepared)
      expect(said("copy_money_amount")).to end_with("Correct it under \"Descriptions\" and save. If it is not a price, press \"Finish review\".")

      save(prepared, copy: { heading: "Messmer", paragraph: Array.new(60, "word").join(" "), features: "LED" })

      expect(open_codes(prepared)).not_to include("copy_money_amount")
    end
  end

  describe "the letters' lines" do
    let(:prepared) { prepare(product([ "A: Tokomaki", "B" ])).prepared }

    it "asks for the words of the letter that has none, and is content with them" do
      visit(prepared)
      note = prepared.reload.notes.select { |entry| entry["code"] == "version_lines_missing" }
      expect(PlainWords::Reasons.call(note, prepared: prepared).sole.sentences.map(&:to_s)).to eq([ "The description does not say what B stands for. Write it under \"What the letters stand for\"." ])

      patch version_lines_admin_product_preparation_path(prepared.supplier_product), params: { version_lines: { "A" => "Tokomaki", "B" => "Sufolaki" } }
      perform_enqueued_jobs(only: ProductPreparationJob)

      expect(prepared.reload.notes.map { |entry| entry["code"] }).not_to include("version_lines_missing")
    end
  end

  describe "a line whose translation failed" do
    it "says that the German words of the letter are missing, while the description has its German text (M1)" do
      stub_openai_pipeline("translation" => ->(body) { openai_translation(body, "with cape" => { "de" => "mit Umhang für 99 €", "fr" => "avec cape" }, "with broken mask" => { "de" => "mit zerbrochener Maske", "fr" => "avec masque brisé" }) })
      prepared = prepare(product([ "A: with cape", "B: with broken mask" ])).prepared
      visit(prepared)
      expect(prepared.translations["de"]).to be_present
      expect(prepared.version_lines_for("de")).to eq([ [ "A", "with cape" ], [ "B", "with broken mask" ] ])
      expect(said("translation_incomplete")).to eq(
        "In German there are no words yet for what A (\"with cape\") and B (\"with broken mask\") stand for, so customers read the English ones. " \
        "Write them under \"What the letters stand for\". If the English words are fine, press \"Finish review\"."
      )

      press("Save lines", version_line_translations: { "de" => { "A" => "mit Umhang", "B" => "mit zerbrochener Maske" } })

      expect(open_codes(prepared)).to eq([])
      expect(prepared.version_lines_for("de").to_h["A"]).to eq("mit Umhang")
    end
  end

  describe "a person's line that may no longer fit" do
    let(:prepared) { prepare(product([ "A: Tokomaki", "B: Sufolaki" ])).prepared }

    it "is sent again once \"Still right\" is ticked and the lines are saved" do
      Imports::Decisions.new(prepared, by: admin.email).correct_version_lines("A" => "The elder sister")
      first, second = variant_named(prepared, "A: Tokomaki"), variant_named(prepared, "B: Sufolaki")
      first.update_columns(edition: "B")
      second.update_columns(edition: "A")
      prepare(prepared, force: %w[version_lines])
      notes = -> { prepared.reload.notes.select { |entry| entry["code"] == "version_lines_outdated" } }
      expect(PlainWords::Reasons.call(notes.call, prepared: prepared).sole.sentences.map(&:to_s)).to eq([
        "The line a person wrote for A may no longer fit: the letter now belongs to other variants. It is kept, but the shop does not get it. " \
        "Tick \"Still right\" under \"What the letters stand for\", or change the line. Then press \"Save lines\"."
      ])

      visit(prepared)
      press("Save lines", version_lines: { "A" => "The elder sister" }, version_lines_keep: %w[A])

      expect(notes.call).to eq([])
    end
  end

  describe "the supplier's data" do
    it "ends with \"Prepare again\" after the listing was read again (S2)" do
      prepared = prepare(product(%w[Regular], variants: [ { full_price: nil, deposit_price: BigDecimal("50") } ])).prepared
      listing = prepared.supplier_product
      visit(prepared)
      code = (open_codes(prepared) & %w[full_price_unknown no_variants]).first
      expect(said(code)).to end_with("Press \"Re-fetch details\" on the tab \"Supplier data\" to see whether that changed. When it is done, press \"Prepare again\".")

      listing.variants.update_all(full_price: BigDecimal("300"), updated_at: Time.current)
      listing.update_columns(last_scraped_at: Time.current, content_changed_at: Time.current)
      visit(prepared)
      expect(open_codes(prepared)).to include(code)
      press("Prepare again")

      expect(open_codes(prepared)).to eq([])
    end
  end

  describe "the franchise" do
    def recognised(name, confidence: "high", match: nil)
      stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("franchise" => name))),
                           "franchise_resolution" => openai_http(openai_answer({ "match" => match, "short_name" => name, "confidence" => confidence })))
    end

    it "is confirmed on the page \"Franchises\", or chosen" do
      recognised("Sakamoto Days")
      prepared = prepare(product(%w[Regular], franchise: "Sakamoto Days")).prepared
      visit(prepared)
      expect(open_codes(prepared)).to eq([ "franchise_unconfirmed" ])
      expect(said("franchise_unconfirmed")).to eq(
        "\"Sakamoto Days\" is not confirmed as a franchise of the shop yet. Confirm it on the page \"Franchises\", or choose another one in the field \"Franchise\"."
      )

      with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => nil) do
        get admin_franchises_path
        press("Confirm", within: "#franchise-#{prepared.franchise_id}")
        expect(@flash).to start_with("\"Sakamoto Days\" is confirmed in the app")
      end
      visit(prepared)

      expect(open_codes(prepared)).to eq([])
    end

    it "is chosen where the app only guesses it" do
      recognised("Elden Rings", match: "Elden Ring", confidence: "low")
      prepared = prepare(product(%w[Regular], franchise: "Elden Rings")).prepared
      visit(prepared)
      expect(prepared.franchise).to be_nil
      expect(said("franchise_uncertain")).to end_with("may mean the franchise \"Elden Ring\". The app is not sure. Choose it in the field \"Franchise\" and save.")

      save(prepared, franchise_id: Franchise.find_by!(name: "Elden Ring").id)

      expect(open_codes(prepared)).to eq([])
    end

    it "is the supplier's where the AI saw another, until a person looked" do
      create(:franchise, name: "Dark Souls")
      recognised("Dark Souls", match: "Dark Souls")
      prepared = prepare(product).prepared
      visit(prepared)
      expect(said("franchise_conflict")).to eq("The supplier says \"Elden Ring\", the AI sees \"Dark Souls\". Check the field \"Franchise\". If it is right, press \"Finish review\".")

      press("Finish review")

      expect(prepared.reload).to have_attributes(state: "ready")
    end
  end

  describe "a listing that may be in the shop already" do
    it "says that the question is closed once the other product was paused, and asks anew (S5)" do
      stub_openai_pipeline
      old = closed_preorder(supplier: supplier, studio: "Dragon Studio", character: "Messmer the Impaler", title: "【PRE-ORDER】Dragon Studio Messmer the Impaler \"Spear\"")
      prepared = prepare(product).prepared
      SuccessorCandidate.create!(prepared_product: old, successor: prepared, product_id: prepared.supplier_product.id)
      prepared.steps.find_by!(name: "successor").update!(result: { "review" => [ { "code" => "successor_undecided", "detail" => PlainWordsExamples::REASONS["successor_undecided"].first } ] })
      Imports::State.refresh!(prepared)
      visit(prepared)
      expect(said("successor_undecided")).to include("The same statue: join")

      Imports::Decisions.new(old, by: admin.email).pause("Waiting.")
      visit(prepared)
      expect(html.text).not_to include("The same statue: join")
      expect(said("successor_undecided")).to eq(
        "The app found a product of the shop that may be the same statue. That question was closed before it was answered. Press \"Prepare again\". The app then looks again."
      )
      press("Prepare again")

      expect(open_codes(prepared)).to eq([])
    end
  end

  describe "\"Finish review\"" do
    it "says how many open points it accepts, and that one of them may be the same statue (S8, N1)" do
      first = prepare(product).prepared
      stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished." ]))))
      prepared = prepare(product(%w[Regular], external_id: "again")).prepared
      visit(prepared)

      expect(open_codes(prepared)).to match_array(%w[model_concerns possible_duplicate])
      expect(said("possible_duplicate")).to start_with("\"#{first.reload.title}\" already has the SKU dragon-studio-messmer.")
      note = "\"Finish review\" accepts 2 open points at once. One of them: this may be the same statue as another product."
      expect(html.css("#finishing-note, #menu-finishing-note").map(&:text)).to eq([ note, note ])
      press("Finish review")
      visit(prepared)

      expect(prepared.reload).to have_attributes(state: "ready")
      expect(html.css("#finishing-note, #menu-finishing-note")).to be_empty
    end

    it "says nothing of a number where one point is open" do
      stub_openai_pipeline("product_analysis" => openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("concerns" => [ "The base looks unfinished." ]))))
      visit(prepare(product).prepared)

      expect(html.css("button").map { |button| button.text.squish }).to include("Finish review")
      expect(html.css("#finishing-note, #menu-finishing-note")).to be_empty
    end
  end

  describe "a push" do
    before { open_shop }

    it "says of a product that is not ready what holds it now (S4)" do
      prepared = prepare(product, model: false).prepared
      look(prepared, "Read the shop (dry run)")
      expect(prepared.reload.state).to eq("waiting")
      expect(html.at_css("#open-points [data-point]")).to be_nil
      expect(said("not_ready")).to eq("The preparation of this product is not finished. Look under \"Steps\" for what it waits for.")

      prepared.update!(state: "excluded", exclusion_reasons: [ { "code" => "explicit_content", "detail" => "explicit_sexual_act", "step" => "image_review" } ])
      visit(prepared)
      expect(said("not_ready")).to eq("This product is excluded from the import (shows what the shop does not sell). There is nothing to do.")
    end

    it "says a SKU is a person's only where it is that variant's (S3)" do
      store_shop_values(editions: EDITIONS)
      prepared = prepare(product(%w[Regular Deluxe])).prepared
      regular, deluxe = %w[Regular Deluxe].map { |name| variant_named(prepared, name) }
      Imports::Decisions.new(prepared, by: admin.email).correct_variant(deluxe, { "sku" => "my-own-deluxe" })
      detail = ->(sku) { [ { "code" => "sku_of_other_statue", "detail" => "\"Some Statue\" (ACTIVE, gid://shopify/Product/1) has the SKU #{sku}, and anna@example.com said it is another statue: this product needs a SKU of its own." } ] }
      todo = ->(sku) { PlainWords::Pushes.call(detail.call(sku), prepared: prepared.reload).sole.sentences.sole.todo }

      expect(todo.call(regular.sku)).to eq("Press \"Prepare again\": it then gets a SKU of its own.")
      expect(todo.call("my-own-deluxe")).to eq("You set the SKU yourself: change it under \"Variants & pricing\".")
    end
  end

  describe "the stock and the prices of a product the app created" do
    let(:sku) { "dragon-studio-messmer" }
    let(:variant) { ShopVariant.sole }

    before { open_shop }

    def created
      prepared = prepare(product).prepared
      look(prepared, "Read the shop (dry run)")
      write(prepared, "Push into the shop…")
      prepared.supplier_product.update_columns(last_scraped_at: Time.current)
      prepared.reload
    end

    # What the shop is sent with the discount's own forms.
    def discount(prepared, amount) = visit(prepared).then { press("Save the discount", shop_variant: variant.id.to_s, amount: amount.to_s) }
    def node = shop.product["variants"]["nodes"].sole

    it "are written by the write after the dry run, not by the dry run (M2)" do
      prepared = created
      regular = node["price"]
      discount(prepared, 50)
      expect(@flash).to eq("Discount saved. It is not in the shop yet. #{WRITE_THE_STOCK}")

      look_for_stock(prepared)
      expect(node["price"]).to eq(regular)
      write_stock(prepared)
      expect(node).to include("compareAtPrice" => regular)

      press("End the discount")
      expect(@flash).to eq("Discount ended. The shop still shows it. #{WRITE_THE_STOCK}")
      look_for_stock(prepared)
      write_stock(prepared)
      expect(node).to include("price" => regular, "compareAtPrice" => nil)
    end

    it "wait for a crossed-out price of the shop to go, and then start the discount" do
      prepared = created
      node["compareAtPrice"] = "9999.00"
      discount(prepared, 50)
      look_for_stock(prepared)
      expect(said("compare_at_in_shop")).to include("#{sku} already has a crossed-out price in the shop, so your discount does not start. Remove the crossed-out price in Shopify. #{WRITE_THE_STOCK}")

      node["compareAtPrice"] = nil
      look_for_stock(prepared)
      expect(said("compare_at_in_shop")).to be_nil
      write_stock(prepared)
      expect(variant.discounts.sole).to be_written
    end

    it "name the two prices to put back where somebody changed them, and go on from there" do
      prepared = created
      discount(prepared, 50)
      look_for_stock(prepared)
      write_stock(prepared)
      price, regular = node.values_at("price", "compareAtPrice")
      press("End the discount")
      node["price"] = "1.00"
      look_for_stock(prepared)
      expect(said("discount_changed_in_shop")).to include("Set them in Shopify to #{price} and #{regular} (crossed out) again. #{WRITE_THE_STOCK}")

      node.merge!("price" => price, "compareAtPrice" => regular)
      look_for_stock(prepared)
      write_stock(prepared)
      expect(node).to include("price" => regular, "compareAtPrice" => nil)
    end

    it "ask for a smaller discount where it is not below the price" do
      prepared = created
      discount(prepared, 50)
      variant.discounts.sole.update_columns(amount_eur: node["price"].to_d + 1)
      look_for_stock(prepared)
      expect(said("discount_not_below_price")).to include("Enter a smaller amount under \"Discounts\".")

      discount(prepared, 20)
      look_for_stock(prepared)
      expect(said("discount_not_below_price")).to be_nil
    end

    it "end a discount whose variant the shop no longer has" do
      prepared = created
      discount(prepared, 50)
      look_for_stock(prepared)
      write_stock(prepared)
      node.merge!("id" => "gid://shopify/ProductVariant/404")
      look_for_stock(prepared)
      expect(said("discount_variant_missing")).to include("End the discount under \"Discounts\".")
    end

    it "are kept again once a variant has the SKU of this page in the shop" do
      prepared = created
      StockEntry.where(shop_variant_id: variant.id).delete_all
      variant.update_columns(managed_since: nil, managed_by: nil, purchases_count_from: nil, location_id: nil)
      node["sku"] = "another-sku"
      look_for_stock(prepared)
      expect(said("stock_not_recorded")).to include("Give each variant in Shopify the SKU the app gave it (\"#{sku}\"), then press \"Check stock and prices (dry run)\".")

      node["sku"] = sku
      look_for_stock(prepared)
      expect(said("stock_not_recorded")).to be_nil
      expect(variant.reload).to be_managed
    end

    it "wait for the supplier's listing, and are refilled by the write" do
      prepared = created
      shop.sell(sku, 2)
      prepared.supplier_product.update_columns(last_error: { "class" => "Http::StatusError", "message" => "…" }, last_scraped_at: 3.days.ago)
      allow(Shopify::Maintenance).to receive(:read_listings)
      look_for_stock(prepared)
      expect(said("supplier_unknown")).to include("#{sku}, so the stock stays as it is. Press \"Re-fetch details\" on the tab \"Supplier data\". When it is done, come back. #{WRITE_THE_STOCK}")

      prepared.supplier_product.update_columns(last_error: nil, last_scraped_at: Time.current)
      look_for_stock(prepared)
      expect(shop.stock_of(sku)).to eq(0)
      write_stock(prepared)
      expect(shop.stock_of(sku)).to eq(2)
    end

    it "send to what is in the way first, where a refill waits for it" do
      prepared = created
      shop.sell(sku, 2)
      Imports::Decisions.new(prepared, by: admin.email).pause("Checking.")
      look_for_stock(prepared)
      expect(said("refill_waits")).to include("Press \"Read the shop (dry run)\": it says what is in the way. When that is settled, come back to the stock. #{WRITE_THE_STOCK}")

      look(prepared, "Read the shop (dry run)")
      expect(said("on_hold")).to eq("A person paused this product. Press \"Release\".")
      press("Release")
      look_for_stock(prepared)
      write_stock(prepared)
      expect(shop.stock_of(sku)).to eq(2)
    end

    it "are read and written anew after a sale came in between" do
      prepared = created
      shop.sell(sku, 2)
      look_for_stock(prepared)
      shop.stock!(sku, 1)
      write_stock(prepared)
      code = html.css("#latest-push [data-problem]").map { |found| found["data-problem"] }.first
      expect(%w[preview_outdated stock_changed_meanwhile]).to include(code)
      expect(said(code)).to end_with(WRITE_THE_STOCK)
      shop.sell(sku, 1)
      look_for_stock(prepared)
      write_stock(prepared)

      expect(shop.stock_of(sku)).to eq(2)
    end

    it "name the place in Shopify where the shop keeps no stock of a variant, or does not know it, or at another location" do
      prepared = created
      stock = node["stock"]
      node["stock"] = []
      look_for_stock(prepared)
      expect(said("stock_not_at_location")).to include("Switch the location on for this variant in Shopify.")
      node["stock"] = stock
      look_for_stock(prepared)
      expect(said("stock_not_at_location")).to be_nil

      item = node["inventoryItem"]["id"]
      node["inventoryItem"]["id"] = "gid://shopify/InventoryItem/404"
      look_for_stock(prepared)
      expect(said("stock_item_missing")).to include("Look at the product's variants in Shopify.")
      node["inventoryItem"]["id"] = item

      variant.update_columns(location_id: "gid://shopify/Location/99")
      look_for_stock(prepared)
      expect(said("stock_location_changed")).to include("Check the locations in Shopify (Settings, Locations).")
    end

    describe "and its draft" do
      # It is in the instalment plan already: without Seal's token no push puts it there.
      def created = super.tap { shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" }) }

      it "lacks nothing the push added, is the same again once changed, and is activated by the write" do
        prepared = created
        node["price"] = "1.00"
        look(prepared, "Check the draft for activation (dry run)")
        expect(said("draft_differs")).to include("Different: a price. Change it here or in Shopify, then press \"Check the draft for activation (dry run)\".")
        node["price"] = format("%.2f", prepared.variants.sole.price_eur)
        look(prepared, "Check the draft for activation (dry run)")
        expect(said("draft_differs")).to be_nil

        write(prepared, "Activate the draft…", confirm: "Activate in #{ShopifyHelpers::SHOP}")
        expect(shop.product["status"]).to eq("ACTIVE")
      end

      it "gets what it lacks from a push, not from the dry run" do
        prepared = created
        shop.product["metafields"]["nodes"].shift
        look(prepared, "Check the draft for activation (dry run)")
        expect(said("draft_incomplete")).to end_with("Press \"Read the shop (dry run)\". If it finds something to write, press \"Push into the shop…\" and confirm.")

        look(prepared, "Read the shop (dry run)")
        write(prepared, "Push into the shop…")
        look(prepared, "Check the draft for activation (dry run)")
        expect(said("draft_incomplete")).to be_nil
      end

      it "waits in the scheduled run for a stock that is lowered by the write (M2)" do
        prepared = created
        prepared.shop_product.update_columns(linked_by: Imports::Automation::BY, created_at: 49.hours.ago)
        shop_stated(variant, 2)
        prepared.supplier_product.update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
        visit(prepared)
        press("Prepare again")
        # A while later: nobody is at the product any more.
        prepared.shop_pushes.update_all(created_at: 2.hours.ago)

        with_env("IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP) do
          visit(prepared)
          expect(html.at_css("#scheduled-activation").text.squish).to end_with("The shop offers more of a variant than there is. #{WRITE_THE_STOCK}")
          look_for_stock(prepared)
          expect(shop.stock_of(sku)).to eq(2)
          write_stock(prepared)
          expect(shop.stock_of(sku)).to eq(0)
          visit(prepared)
          expect(html.at_css("#scheduled-activation").text).not_to include("more of a variant than there is")
        end
      end
    end
  end

  # What holds back a draft the scheduled run created, or a stock it wrote.
  describe "the scheduled run waits" do
    let(:sku) { "dragon-studio-messmer" }
    let(:variant) { ShopVariant.sole }
    let(:run) { ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: 50.hours.ago, finished_at: 50.hours.ago, batch_limit: 10) }

    around { |example| with_env("IMPORT_AUTOMATION" => "activate", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP) { example.run } }

    before { open_shop }

    # A complete draft of the scheduled run, 49 hours old, nobody at it.
    def draft
      prepared = prepare(product).prepared
      look(prepared, "Read the shop (dry run)")
      write(prepared, "Push into the shop…")
      shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
      prepared.reload.shop_product.update_columns(linked_by: Imports::Automation::BY, created_at: 49.hours.ago)
      prepared.supplier_product.update_columns(last_scraped_at: Time.current)
      shop_stated(variant, 2)
      visit(prepared)
      press("Prepare again")
      left_alone(prepared)
    end

    # A while later: the person at it has gone.
    def left_alone(prepared) = prepared.tap { prepared.shop_pushes.where("created_at > ?", 1.hour.ago).update_all(created_at: 2.hours.ago) }

    def waits(prepared)
      visit(prepared)
      html.at_css("#scheduled-activation").text.squish.delete_prefix("Scheduled run ")
    end
    def refusal(prepared) = Imports::Automation::ActivationCheck.new.refusal(prepared.reload)&.code

    # Nothing is missing, so no push is offered: the sentence must not end in one.
    def activated_as_said(prepared)
      look(prepared, "Read the shop (dry run)")
      expect(html.css("a").map { |link| link.text.squish }).not_to include("Push into the shop…")
      look(prepared, "Check the draft for activation (dry run)")
      write(prepared, "Activate the draft…", confirm: "Activate in #{ShopifyHelpers::SHOP}")
      expect(shop.product["status"]).to eq("ACTIVE")
    end

    SEE_AND_ACTIVATE = "Press \"Read the shop (dry run)\" to see whether something is missing. Then activate it yourself.".freeze

    it "for nobody where the draft is what was planned" do
      prepared = draft

      expect(refusal(prepared)).to be_nil
      expect(waits(prepared)).to start_with("The scheduled run activates this draft from")
    end

    it "for a look at a draft whose creation may have failed" do
      prepared = draft
      ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: prepared.shop_pushes.where(dry_run: true).first, shop_domain: ShopifyHelpers::SHOP,
                             started_at: 49.hours.ago, status: "failed", finished_at: 49.hours.ago)
      prepared.shop_pushes.written.update_all(created_at: 50.hours.ago)

      expect(waits(prepared)).to eq("This draft is not activated by itself now. The scheduled run may not have created this draft completely. #{SEE_AND_ACTIVATE}")
      activated_as_said(prepared)
    end

    it "for a person whose push failed" do
      prepared = draft
      prepared.shop_pushes.written.sole.dup.tap { |push| push.assign_attributes(run_id: SecureRandom.uuid, status: "failed", created_at: 2.hours.ago) }.save!

      expect(waits(prepared)).to eq("This draft is not activated by itself now. The last push somebody made failed. #{SEE_AND_ACTIVATE}")
      activated_as_said(prepared)
    end

    it "for the person who works on it, and for a release" do
      prepared = draft
      look(prepared, "Check stock and prices (dry run)")
      expect(waits(prepared)).to end_with("Somebody is working on this product. The scheduled run waits until they are done.")
      left_alone(prepared)
      expect(refusal(prepared)).to be_nil

      Imports::Decisions.new(prepared, by: admin.email).pause("Checking.")
      expect(waits(prepared)).to end_with("The product is on hold. Press \"Release\".")
      press("Release")
      left_alone(prepared)
      expect(refusal(prepared)).to be_nil
    end

    it "for a stock that is not known, and for something to sell" do
      prepared = draft
      variant.update_columns(shop_available: nil, shop_available_at: 10.years.ago)
      expect(waits(prepared)).to end_with("The shop's stock of a variant is not known yet. The app reads it by itself, at the latest with the daily run.")

      shop.sell(sku, 2)
      Stock::Reconciliation.new(client: shopify_client).call
      prepared.supplier_product.update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
      prepare(prepared)
      expect(waits(prepared)).to include("There is nothing to sell: no variant has a unit, at the supplier or your own.")
    end

    it "for the real numbers after a stock write that may not have arrived, on both pages" do
      prepared = draft
      ScheduledMaintenance.create!(prepared_product: prepared, import_run: run, preview: prepared.shop_pushes.where(dry_run: true).first, shop_domain: ShopifyHelpers::SHOP,
                                   started_at: 90.minutes.ago, status: "failed", finished_at: 90.minutes.ago, lowers: true, cuts_to_zero: true)
      visit(prepared)
      expect(html.at_css("#stock-in-doubt").text.squish).to end_with("Press \"Check stock and prices (dry run)\". Until then the scheduled run leaves this stock alone.")
      get admin_import_runs_path
      expect(html.at_css("#stock-doubts").text.squish).to end_with("Press \"Check stock and prices (dry run)\" on the page of each.")

      look_for_stock(prepared)

      expect(html.at_css("#stock-in-doubt")).to be_nil
      get admin_import_runs_path
      expect(html.at_css("#stock-doubts")).to be_nil
    end

    it "for the next day after an error, and after it tried often" do
      prepared = draft
      variant.update_columns(shop_available: 5)
      check = ->(now) { Imports::Automation::MaintenanceCheck.new(now: now).refusal(prepared.reload) }
      today = ImportRun.create!(stage: "activate", status: "done", trigger: "cli", started_at: Time.current, finished_at: Time.current, batch_limit: 10, stock_errors: [ prepared.id ])
      expect(check.call(Time.current).detail).to eq("An error stopped the scheduled run at this stock today. It tries again tomorrow.")
      expect(check.call(1.day.from_now)&.code).to be_nil

      ImportRun.where(id: today.id).update_all(stock_errors: [])
      6.times do
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: Imports::Automation::BY, created_at: 2.hours.ago, finished_at: 2.hours.ago)
        ScheduledMaintenance.create!(prepared_product: prepared, import_run: today, preview: preview, shop_domain: ShopifyHelpers::SHOP,
                                     started_at: Time.current, status: "done", finished_at: Time.current, lowers: true, cuts_to_zero: false)
      end
      expect(check.call(Time.current).detail).to start_with("The scheduled run set out to write this stock 6 times today and goes on tomorrow.")
      expect(check.call(1.day.from_now)&.code).to be_nil
    end
  end

  describe "a product the shop had" do
    it "is kept after the take-over, and written by the write" do
      open_shop(products: [ shop_product(variants: [ shop_variant("sku" => "dragon-studio-messmer") ]) ])
      shop.stock!("dragon-studio-messmer", 5)
      prepared = prepare(product).prepared
      Imports::Decisions.new(prepared, by: admin.email).link_shop_product(ShopifyHelpers::SHOP_PRODUCT_ID, basis: "title")
      look_for_stock(prepared)
      expect(said("stock_not_taken_over")).to include("The shop had this product before the app, so the app does not touch its stock. To let the app keep it, use \"Take the stock over\".")

      press("Take the stock over", units: { ShopVariant.sole.id.to_s => "1" })
      expect(@flash).to eq("The app keeps the stock from now on. #{WRITE_THE_STOCK}")
      look_for_stock(prepared)
      expect(said("stock_not_taken_over")).to be_nil
      expect(shop.stock_of("dragon-studio-messmer")).to eq(5)
      write_stock(prepared)
      expect(shop.stock_of("dragon-studio-messmer")).to eq(1)
    end
  end
end
