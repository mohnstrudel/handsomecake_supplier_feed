require "rails_helper"

# The "Prepared data" tab of a product and what a person can do there.
RSpec.describe "Admin prepared product", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  def listing(**changes) = supplier_listing(**attributes, **changes)
  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def tab(product) = admin_product_preparation_path(product)
  def analysis(**changes) = openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge(changes.stringify_keys)))

  # Runs what the admin action queued, as the job would.
  def run_queued
    perform_enqueued_jobs(only: ProductPreparationJob)
  end

  def with_model
    with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { yield }
  end

  it "needs a signed-in administrator" do
    product = listing
    delete admin_logout_path

    get tab(product)
    expect(response).to redirect_to(admin_login_path)
    post tab(product)
    expect(response).to redirect_to(admin_login_path)
    patch tab(product), params: { prepared: { character: "X" } }
    expect(response).to redirect_to(admin_login_path)
    expect(PreparedProduct.count).to eq(0)
  end

  describe "a listing that has not been prepared" do
    it "offers to prepare it and shows the tabs" do
      product = listing

      get tab(product)

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("This listing has not been prepared for the shop yet.", "Supplier data", "Prepared data", "History")
      expect(page.at_css("form[action='#{tab(product)}'][method='post']")).to be_present
    end

    it "takes it in and queues the preparation; without model work the prices are there and the rest waits" do
      product = listing(variants: [ { name: "Regular", full_price: BigDecimal("609"), currency: "USD" } ])

      expect { post tab(product) }.to have_enqueued_job(ProductPreparationJob)
      expect(response).to redirect_to(tab(product))
      prepared = PreparedProduct.sole
      expect(prepared.run_requested_at).to be_present

      run_queued

      expect(prepared.reload).to have_attributes(state: "waiting", run_requested_at: nil)
      expect(prepared.variants.sole.price_eur).to be_present
      expect(openai_requests).to be_empty
      get tab(product)
      expect(page_text).to include("No AI at the moment: the AI is switched off in the settings (IMPORT_AI_ENABLED)", "609.00 USD at the supplier")
    end

    it "does not prepare twice" do
      product = listing

      post tab(product)
      post tab(product)

      expect(PreparedProduct.count).to eq(1)
    end

    it "sends every other action back" do
      product = listing

      patch tab(product), params: { prepared: { character: "X" } }

      expect(response).to redirect_to(tab(product))
      follow_redirect!
      expect(alert_text).to eq("This product has not been prepared yet.")
    end
  end

  describe "a prepared product" do
    let(:product) { listing }
    let(:prepared) { prepare(product).prepared }

    it "shows what was prepared, where each value comes from, and what was found" do
      stub_openai_pipeline("product_analysis" => analysis(concerns: [ "The base looks unfinished." ]))
      prepared

      get tab(product)

      expect(response).to have_http_status(:ok)
      expect(page.at_css("input[name='prepared[title]']")["value"]).to start_with("Elden Ring - Messmer |")
      expect(page.at_css("input[name='prepared[character]']")["value"]).to eq("Messmer")
      expect(page.at_css("select[name='prepared[franchise_id]'] option[selected]").text).to eq("Elden Ring")
      expect(page.at_css("textarea[name='prepared[copy][paragraph]']").text.strip).to start_with("word word")
      expect(page.at_css("input[name='prepared[translations][de][heading]']")["value"]).to eq("Messmer der Pfähler")
      expect(page.at_css("input[name='variant[sku]']")["value"]).to eq(prepared.variants.first.sku)
      expect(page_text).to include("model_concerns", "The base looks unfinished.", "If nothing is wrong, press \"Finish review\".", "Finish review", "2 of 2 approved")
      expect(page_text).to include("eligibility", "translation", "succeeded")
    end

    # Main or side for this product alone (#121): a form of its own beside the franchise.
    describe "main or side" do
      def form = page.at_css("#details form[data-standing-form]")
      def chosen = form.at_css("select[name='standing'] option[selected]")&.then { |option| [ option["value"], option.text ] }
      def line = page.at_css("#details [data-standing-line]").text.squish
      def sort_franchise(standing) = Franchises::Directory.new.set_standing(Franchise.find_by!(name: "Elden Ring"), standing, by: admin.email)

      # The first choice names what the franchise is, not what the product counts as now.
      it "names in \"as its franchise\" what the franchise is, also for a product set apart" do
        sort_franchise("main")
        prepared.update_columns(standing: "side")
        get tab(product)

        expect(form.css("select[name='standing'] option").map(&:text)).to eq([ "As its franchise (main now)", "Main product", "Side product" ])
        expect(chosen).to eq([ "side", "Side product" ])
        expect(line).to eq("Counts as a side product: set for this product alone, whatever its franchise is.")
      end

      it "offers \"as its franchise\", main and side, and says what the product counts as and whose word that is" do
        prepared
        get tab(product)

        expect([ form["action"], form.at_css("input[name='_method']")["value"] ]).to eq([ standing_admin_product_preparation_path(product), "patch" ])
        expect(form.css("select[name='standing'] option").map { |option| [ option["value"], option.text ] })
          .to eq([ [ "", "As its franchise (side now)" ], [ "main", "Main product" ], [ "side", "Side product" ] ])
        expect(page.at_css("label[for='prepared-standing']").text).to eq("Main or side")
        expect(chosen).to eq([ "", "As its franchise (side now)" ])
        expect(line).to eq("Counts as a side product: nobody sorted its franchise “Elden Ring” into main or side yet. Sort it on the page “Franchises”, or set this product apart here.")
        expect(page.at_css("#details [data-standing-line] a")["href"]).to eq(admin_franchises_path(anchor: "sorting"))

        sort_franchise("main")
        get tab(product)
        expect(chosen).to eq([ "", "As its franchise (main now)" ])
        expect(line).to eq("Counts as a main product, as its franchise “Elden Ring”.")
      end

      it "says so of a product without a franchise" do
        prepared.update_columns(franchise_id: nil)
        get tab(product)

        expect(line).to eq("Counts as a side product: it has no franchise. Choose its franchise above, or set this product apart here.")
      end

      # Where the scheduled run passes the product over (#121), the page says why and what to do.
      describe "a side product whose turn has not come" do
        let(:drafts) { { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SINCE" => "2000-01-01" } }

        def turn = page.at_css("#details [data-turn-line]")&.text&.squish

        before do
          # Another franchise is main, a side product went out an hour ago, and this product has the run's dry run.
          Franchises::Directory.new.set_standing(create(:franchise, name: "Main Saga"), "main", by: admin.email)
          other = create(:prepared_product, standing: "side")
          ShopProduct.create!(prepared_product: other, shopify_product_id: "gid://shopify/Product/9001", origin: "created", linked_by: admin.email, created_at: 1.hour.ago)
          expect(prepared.state).to eq("ready")
          prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: Time.current,
                                       steps: [ { "name" => "create_product", "status" => "planned" } ])
        end

        it "says that it waits its turn, why it counts as side, and what to do" do
          with_env(drafts) { get tab(product) }

          expect(turn).to eq(
            "Waits its turn. It is a side product, and the last side product went out 1 hour ago. Since then no main product was created. " \
            "The scheduled run creates it after 3 main products, or a day after the last side one. Push it yourself to send it now. " \
            "It counts as a side product because nobody sorted its franchise \"Elden Ring\" yet: sort it on the page \"Franchises\"."
          )
        end

        # Only what is true: main products the run would create next are in line, they did not go out.
        it "says of main products that stand before it that they are in line, not that they were created" do
          2.times do |index|
            ahead = create(:prepared_product, state: "ready", eligibility: "eligible", standing: "main",
                                              supplier_product: create(:product, :published, first_seen_at: (index + 1).minutes.ago))
            ahead.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, finished_at: Time.current,
                                      steps: [ { "name" => "create_product", "status" => "planned" } ])
          end
          # The newest listing comes first in the line: this one is older than the two.
          product.update_columns(first_seen_at: 1.day.ago)

          with_env(drafts) { get tab(product) }

          expect(turn).to include("the last side product went out 1 hour ago. Since then no main product was created, and 2 main products are ahead of it in line. The scheduled run")
        end

        describe "that waited 14 days" do
          let(:waited) do
            "The scheduled run no longer creates it, also if its franchise is sorted as main. Push it yourself, exclude it, or mark this product itself as a main product."
          end

          before do
            run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: 15.days.ago, finished_at: 15.days.ago, batch_limit: 1)
            DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: 14.days.ago)
          end

          it "says that it is a person's to decide, in every stage" do
            with_env(drafts) { get tab(product) }
            expect(turn).to start_with("Waited 14 days for its turn, since ")
            expect(turn).to end_with(waited)

            get tab(product)
            expect(turn).to end_with(waited)
          end

          # The owner, 2026-12-23: "Und aus der Stau-Liste nichts veröffentlichen, das entscheide ich dann manuell".
          it "goes on saying so once its franchise is sorted as main, beside the line that says it counts as main" do
            sort_franchise("main")

            with_env(drafts) { get tab(product) }

            expect(line).to eq("Counts as a main product, as its franchise “Elden Ring”.")
            expect(turn).to end_with(waited)
          end

          it "says it no more once a person marked the product itself as main" do
            patch standing_admin_product_preparation_path(product), params: { standing: "main" }

            with_env(drafts) { get tab(product) }

            expect(line).to eq("Counts as a main product: set for this product alone, whatever its franchise is.")
            expect(turn).to be_nil
          end

          it "names what else is open, a blocked dry run of a closed pre-order too" do
            prepared.shop_pushes.create!(dry_run: true, status: "blocked", action: "create", started_by: Imports::Automation::BY, finished_at: Time.current,
                                         problems: [ { "code" => "stock_undecided", "detail" => "…", "blocks" => true } ])

            with_env(drafts) { get tab(product) }

            expect(turn).to end_with("#{waited} Something else is open too: Something is in the way: Starting stock not known. Look under \"Shop\".")
          end
        end

        it "says nothing where the scheduled run creates no drafts, where the product is main, or where another reason holds it" do
          get tab(product)
          expect(turn).to be_nil
          with_env(drafts.merge("IMPORT_AUTOMATION" => "dry_run")) { get tab(product) }
          expect(turn).to be_nil

          prepared.update_columns(standing: "main")
          with_env(drafts) { get tab(product) }
          expect(turn).to be_nil

          prepared.update_columns(standing: nil, hold: "paused")
          with_env(drafts) { get tab(product) }
          expect(turn).to be_nil
        end
      end

      it "sets the product apart, logs who did, and queues nothing" do
        sort_franchise("main")
        prepared

        expect { patch standing_admin_product_preparation_path(product), params: { standing: "side" } }.not_to have_enqueued_job

        expect(response).to redirect_to(admin_product_preparation_path(product, anchor: "field-franchise"))
        expect(flash[:notice]).to eq("This product now counts as a side product, whatever its franchise is. If you want to push it, read the shop again first.")
        expect(prepared.reload).to have_attributes(standing: "side", run_requested_at: nil)
        expect(prepared.decisions.order(:id).last).to have_attributes(action: "set_standing", decided_by: admin.email, details: { "standing" => "side", "was" => "as its franchise" })

        get tab(product)
        expect(chosen).to eq([ "side", "Side product" ])
        expect(line).to eq("Counts as a side product: set for this product alone, whatever its franchise is.")
      end

      it "hands the product back to its franchise, says when nothing changed, and refuses a value that is none of the three" do
        sort_franchise("main")
        Imports::Decisions.new(prepared, by: admin.email).set_standing("side")

        patch standing_admin_product_preparation_path(product), params: { standing: "" }
        expect(flash[:notice]).to eq("This product follows its franchise again: it counts as a main product. If you want to push it, read the shop again first.")
        expect(prepared.reload.standing).to be_nil

        patch standing_admin_product_preparation_path(product)
        expect(flash[:notice]).to eq("Nothing was changed.")
        patch standing_admin_product_preparation_path(product), params: { standing: "both" }
        expect(flash[:alert]).to eq("Choose \"as its franchise\", main or side.")
        expect(prepared.decisions.where(action: "set_standing").count).to eq(2)
      end
    end

    it "corrects fields, locks them and prepares again, so that the title follows" do
      prepared

      expect {
        patch tab(product), params: { prepared: { character: "Messmer the Impaler", title: prepared.title, studio: "Dragon Studio", edition_size: "288", release_date: "2027-12-31" } }
      }.to have_enqueued_job(ProductPreparationJob).with(prepared.id, force: [], by: admin.email)
      follow_redirect!
      expect(notice_text).to eq("Saved and locked: character, release date, edition size. Preparing again…")

      with_model { run_queued }

      prepared.reload
      expect(prepared).to have_attributes(character: "Messmer the Impaler", edition_size: 288, release_date: Date.new(2027, 12, 31), release_date_basis: "manual")
      expect(prepared.locked_fields).to match_array(%w[character edition_size release_date release_date_basis])
      expect(prepared.title).to start_with("Elden Ring - Messmer the Impaler |")
      expect(prepared.decisions.sole).to have_attributes(action: "correct", decided_by: admin.email)

      get tab(product)
      # A locked field carries its lock and its "Unlock" (#77, PR 4: no card "Locked fields").
      expect(%w[character edition_size release_date].map { |name| page.at_css("label[for='prepared_#{name}']").ancestors("tr").first.at_css(".product-data-origin").text.squish })
        .to eq([ "Person Unlock" ] * 3)
      expect(page.css("form[action*='unlock']").map { |form| form["action"][/field=(\w+)/, 1] }).to match_array(%w[character edition_size release_date])
    end

    it "changes nothing and queues nothing when the form is saved as it was" do
      prepared
      get tab(product)
      fields = page.css("input[name^='prepared['], textarea[name^='prepared[']").to_h { |input| [ input["name"], input.name == "textarea" ? input.text.sub(/\A\n/, "") : input["value"].to_s ] }
      fields["prepared[franchise_id]"] = prepared.franchise_id.to_s
      fields["prepared[warehouse_location]"] = prepared.warehouse_location.to_s

      expect { patch tab(product), params: Rack::Utils.parse_nested_query(fields.to_query) }.not_to have_enqueued_job(ProductPreparationJob)

      follow_redirect!
      expect(notice_text).to eq("Nothing was changed.")
      expect(prepared.reload.locked_fields).to eq([])
      expect(prepared.decisions).to be_empty
    end

    it "takes a description a person wrote, and its translations" do
      prepared

      patch tab(product), params: { prepared: {
        copy: { heading: " A new heading ", paragraph: "First line.\r\nSecond line.", features: "LED flame\r\n\r\n  Two heads " },
        translations: { de: { heading: "Neu", paragraph: "Ein Absatz.", features: "LED-Flamme" }, fr: { heading: "", paragraph: "", features: "" } }
      } }

      prepared.reload
      expect(prepared.copy).to eq("heading" => "A new heading", "paragraph" => "First line. Second line.", "features" => [ "LED flame", "Two heads" ])
      expect(prepared.translations).to eq("de" => { "heading" => "Neu", "paragraph" => "Ein Absatz.", "features" => [ "LED-Flamme" ] })
      expect(prepared.locked_fields).to match_array(%w[copy translations])
    end

    it "refuses a value that is not what the field takes, and changes nothing" do
      prepared

      patch tab(product), params: { prepared: { release_date: "soon", edition_size: "many", character: "Someone", dimensions: { height: "tall" }, franchise_id: "999999" } }

      follow_redirect!
      expect(alert_text).to include("Release date: not a date", "Edition size: not a whole number", "Dimensions: centimetres as numbers", "Franchise: not one of the shop's franchises.")
      expect(prepared.reload).to have_attributes(character: "Messmer", locked_fields: [])
    end

    it "ignores fields the form does not have" do
      prepared

      patch tab(product), params: { prepared: { state: "ready", hold: "excluded", import_key: "x", analysis: { franchise: "X" }, locked_fields: [ "title" ] } }

      expect(prepared.reload).to have_attributes(state: "ready", hold: nil, locked_fields: [])
      expect(prepared.import_key).to start_with("fnc:")
    end

    it "registers a franchise a person types, as one of the shop's" do
      prepared

      patch tab(product), params: { prepared: { franchise_id: prepared.franchise_id.to_s, new_franchise: " Shadow of the Erdtree " } }

      franchise = Franchise.find_by!(name: "Shadow of the Erdtree")
      expect(franchise).to have_attributes(status: "confirmed", origin: "manual")
      expect(prepared.reload).to have_attributes(franchise_id: franchise.id, locked_fields: %w[franchise_id])
    end

    it "corrects a variant: price, SKU, scale" do
      variant = prepared.variants.first

      patch variant_admin_product_preparation_path(product, variant), params: { variant: { name: variant.name, scale: "1/4", sku: "DRA-MESS-CUSTOM", price_eur: "549,00", edition: variant.edition.to_s, color: "" } }

      follow_redirect!
      expect(notice_text).to eq("Saved and locked: sku, scale, price eur. Preparing again…")
      expect(variant.reload).to have_attributes(scale: "1:4", sku: "DRA-MESS-CUSTOM", price_eur: BigDecimal("549"))
      expect(variant.locked_fields).to match_array(%w[scale sku price_eur])

      with_model { run_queued }
      expect(variant.reload).to have_attributes(sku: "DRA-MESS-CUSTOM", price_eur: BigDecimal("549"), price_status: "manual")
      expect(prepared.reload.title).to include("1:4")
    end

    it "refuses a price that is not an amount and a SKU another variant has" do
      other = prepare(listing(external_id: "99", source_url: "https://www.fanaticanimestore.com/other/", character: "Malenia", original_title: "Elden Ring Malenia 1/6")).prepared
      variant = prepared.variants.first

      patch variant_admin_product_preparation_path(product, variant), params: { variant: { price_eur: "about 500" } }
      follow_redirect!
      expect(alert_text).to eq("Price: an amount in EUR such as 549 or 549.00.")

      patch variant_admin_product_preparation_path(product, variant), params: { variant: { sku: other.variants.first.sku.downcase } }
      follow_redirect!
      expect(alert_text).to eq("Sku has already been taken")
      expect(variant.reload.locked_fields).to eq([])
    end

    it "does not reach a variant or an image of another product" do
      other = prepare(listing(external_id: "99", source_url: "https://www.fanaticanimestore.com/other/", character: "Malenia", original_title: "Elden Ring Malenia 1/6")).prepared
      prepared

      patch variant_admin_product_preparation_path(product, other.variants.first), params: { variant: { sku: "X" } }
      expect(response).to have_http_status(:not_found)
      patch image_admin_product_preparation_path(product, other.images.first, decision: "exclude")
      expect(response).to have_http_status(:not_found)
      expect(other.images.first.reload.status).to eq("approved")
    end

    # From 1000 USD on the rules name no shipping: a person enters it next to the price (#48).
    describe "the shipping cost of a variant" do
      let(:stated) do
        [ { "region" => "United States", "cost" => "$40/40-65USD" }, { "region" => "EU", "scale_version" => "1/4", "cost" => "$50/50-75USD" } ]
      end
      let(:product) do
        listing(
          variants: [
            { variant_key: "big", name: "Regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("1395") },
            { variant_key: "small", name: "Deluxe", options: { "Edition" => "Deluxe" }, full_price: BigDecimal("609") }
          ],
          raw_data: { "source_values" => { "shipping_costs" => stated } }
        )
      end
      let(:big) { prepared.variants.find_by!(variant_key: "big") }

      # The shop's editions the option values are read against (#73).
      before { store_shop_values(editions: %w[Regular Deluxe]) }
      let(:small) { prepared.variants.find_by!(variant_key: "small") }

      def shipping_field(variant) = page.at_css("input[name='variant[manual_shipping_cost_eur]'][form='variant-#{variant.id}']")

      it "is asked for next to the price where the rules name none, beside what the supplier's page states" do
        prepared

        get tab(product)

        expect(shipping_field(big)).to be_present
        expect(shipping_field(big)["value"]).to be_nil
        expect(page.at_css("label[for='variant-#{big.id}-shipping']").text).to eq("Shipping EUR")
        expect(shipping_field(small)).to be_nil
        expect(page_text).to include(
          "shipping_cost_required", "Enter \"Shipping EUR\" of the variant under \"Variants & pricing\".",
          "manual_price_required", "Enter \"Price EUR\" of the variant under \"Variants & pricing\".",
          "The supplier's page states for shipping to each region, in its words (not converted, not counted): United States: $40/40-65USD EU · 1/4: $50/50-75USD"
        )
        expect(page_text.scan("The supplier's page states for shipping").size).to eq(1)
        expect(page.css("[style]")).to be_empty
      end

      it "shows no statement where the supplier's page states nothing" do
        product.update!(raw_data: {})
        prepared

        get tab(product)

        expect(shipping_field(big)).to be_present
        expect(page_text).not_to include("The supplier's page states for shipping")
      end

      it "takes a price and a shipping in one save: the cost is the purchase price plus it" do
        patch variant_admin_product_preparation_path(product, big), params: { variant: { price_eur: "3290", manual_shipping_cost_eur: "400,00" } }

        follow_redirect!
        expect(notice_text).to eq("Saved and locked: price eur, shipping cost. Preparing again…")
        expect(big.reload).to have_attributes(manual_shipping_cost_eur: BigDecimal("400"), locked_fields: %w[price_eur manual_shipping_cost_eur])

        run_queued
        expect(big.reload).to have_attributes(cost_per_item_eur: BigDecimal("1713.94"), shipping_cost_basis: "manual", price_status: "manual")

        get tab(product)
        expect(shipping_field(big)["value"]).to eq("400.00")
        expect(page_text).to include("shipping 400.00 EUR (entered by a person)", "cost per item 1,713.94 EUR", "unlock shipping cost")
        expect(page_text).not_to include("shipping_cost_required")
      end

      it "refuses a shipping that is no amount, and one where a tier names it" do
        patch variant_admin_product_preparation_path(product, big), params: { variant: { manual_shipping_cost_eur: "-5" } }
        follow_redirect!
        expect(alert_text).to eq("Shipping cost: an amount in EUR, 0 or more, such as 250 or 250.00.")

        patch variant_admin_product_preparation_path(product, small), params: { variant: { manual_shipping_cost_eur: "400" } }
        follow_redirect!
        expect(alert_text).to eq("Deluxe / 1:6: 609.0 USD at the supplier. The app works out the shipping for this price by itself. You enter it only from 1000 USD on.")

        expect([ big.reload.locked_fields, small.reload.locked_fields ]).to eq([ [], [] ])
        expect(prepared.decisions.where(action: "correct_variant")).to be_empty
      end

      it "says that a person's shipping does not count once a tier names the shipping, and offers to hand it back" do
        patch variant_admin_product_preparation_path(product, big), params: { variant: { price_eur: "3290", manual_shipping_cost_eur: "400" } }
        run_queued
        product.variants.find_by!(variant_key: "big").update!(full_price: BigDecimal("900"))
        prepare(prepared)

        get tab(product)

        expect(shipping_field(big)).to be_nil
        expect(page_text).to include(
          "manual_shipping_unused",
          "The shipping cost a person entered (400.00 EUR) counts only from 1000 USD on: for this price the rules name the shipping.",
          "unlock shipping cost"
        )
        expect(page_text).not_to include("The supplier's page states for shipping")
      end

      it "is handed back: from the next run on it no longer counts" do
        patch variant_admin_product_preparation_path(product, big), params: { variant: { price_eur: "3290", manual_shipping_cost_eur: "400" } }
        run_queued

        expect { patch unlock_admin_product_preparation_path(product, field: "manual_shipping_cost_eur", variant_id: big.id) }.to have_enqueued_job(ProductPreparationJob)
        follow_redirect!
        expect(notice_text).to eq("The shipping cost you entered no longer counts, from the next preparation on.")

        run_queued
        expect(big.reload).to have_attributes(manual_shipping_cost_eur: nil, cost_per_item_eur: nil, locked_fields: %w[price_eur])
        expect(codes(prepared.reload.review_reasons)).to include("shipping_cost_required")
      end
    end

    # The owner, 2026-12-14 (#73): the fields are dropdowns with the shop's values.
    describe "edition, colour and scale of a variant" do
      let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

      before { store_shop_values(editions: [ "Regular", "Deluxe", "Ex" ], colours: [ "Pink", "Black" ], scales: [ "1:6", "1:4", "POP", "S plus" ]) }

      def field(name) = page.at_css("select[name='variant[#{name}]']")
      def options(name) = field(name)&.css("option").to_a.map { |option| option["value"] }
      def chosen(name) = field(name).css("option[selected]").map { |option| [ option["value"], option.text.squish ] }

      # The owner, 2026-12-15 (#79): a list that showed only what matches the
      # field's value could not switch "With LED" to "Deluxe".
      it "offer every entry of the shop in a select per field, whatever the field holds, and say where each value came from" do
        prepared.variants.first.update!(color: "Pink", scale: "1:6")
        get tab(product)

        expect(options("edition")).to eq([ "", "Deluxe", "Regular" ])
        expect(options("color")).to eq([ "", "Black", "Pink" ])
        expect(options("scale")).to eq([ "", "1:4", "1:6", "POP", "S plus" ])
        expect(chosen("edition")).to eq([ [ "Regular", "Regular" ] ])
        expect(chosen("color")).to eq([ [ "Pink", "Pink" ] ])
        expect(chosen("scale")).to eq([ [ "1:6", "1:6" ] ])
        expect(page.css("datalist, input[list]")).to be_empty
        %w[scale edition color].each do |name|
          expect(page.css("input[name='variant[#{name}]']")).to be_empty
          expect(field(name)["form"]).to eq("variant-#{prepared.variants.first.id}")
        end
        row = field("edition").ancestors("td").first.text.squish
        expect(row).to include("Edition Rule")
        expect(page_text).to include("Scale, edition and colour are the shop's entries", "2 editions, 2 colours", "Read the shop's entries again")
      end

      it "offer an empty choice and select it where the field holds nothing" do
        prepared.variants.first.update!(color: nil)
        get tab(product)

        expect(chosen("color")).to eq([ [ "", "(none)" ] ])
      end

      it "offer a value the variant holds that is no entry, marked and selected, so that saving another field keeps it" do
        variant = prepared.variants.first
        variant.update!(edition: "With LED", color: "Ex")
        get tab(product)

        expect(options("edition")).to eq([ "", "With LED", "Deluxe", "Regular" ])
        expect(chosen("edition")).to eq([ [ "With LED", "With LED (not an entry of the shop)" ] ])
        expect(chosen("color")).to eq([ [ "Ex", "Ex (not an entry of the shop)" ] ])
        expect(field("edition").css("option[data-foreign]").map { |option| option["value"] }).to eq([ "With LED" ])

        patch variant_admin_product_preparation_path(product, variant), params: { variant: { edition: "With LED", color: "Ex", scale: "1:4" } }
        expect(variant.reload).to have_attributes(edition: "With LED", color: "Ex", scale: "1:4")
      end

      it "are made searchable by the combobox controller, from a template in the page" do
        variant = prepared.variants.first
        get tab(product)

        %w[scale edition color].each do |name|
          holder = field(name).parent
          expect(holder["data-controller"]).to eq("combobox")
          expect(field(name)["data-combobox-target"]).to eq("select")
          expect(field(name)["id"]).to eq("variant-#{variant.id}-#{name}")
          template = holder.at_css("template[data-combobox-target='template']")
          expect(template).to be_present, "no template for #{name}"
          parts = Nokogiri::HTML.fragment(template.inner_html)
          input = parts.at_css("input[data-combobox-part='input']")
          listbox = parts.at_css("[data-combobox-part='listbox']")
          expect(input.to_h).to include("role" => "combobox", "aria-autocomplete" => "list", "aria-expanded" => "false",
                                        "aria-controls" => listbox["id"], "form" => "variant-#{variant.id}")
          expect(input["name"]).to be_nil
          expect(listbox["role"]).to eq("listbox")
          expect(parts.at_css("[data-combobox-part='option']")["role"]).to eq("option")
          expect(parts.at_css("[data-combobox-part='empty']").to_h).to include("role" => "status", "aria-live" => "polite", "data-message" => "No entry of the shop matches.")
          expect(parts.css("[data-combobox-part='popup'], [data-combobox-part='empty'], [data-combobox-part='label']").size).to eq(3)
          # The Content Security Policy refuses a style attribute; the list is placed by script.
          expect(parts.css("[style]")).to be_empty
        end
        importmap = JSON.parse(page.at_css("script[type='importmap']").text)
        expect(importmap.fetch("imports")).to include("controllers/combobox_controller")
      end

      it "show the supplier's own option values as the variant's first cell, its name under them" do
        product.variants.sole.update!(options: { "Version" => "Battle Damaged" })
        prepared
        get tab(product)

        cell = page.at_css("#variants tbody td")
        expect([ cell["data-label"], cell.css("span").map { |line| line.text.squish } ]).to eq([ "Supplier's option", [ "Version: Battle Damaged", prepared.variants.sole.name ] ])
      end

      it "refuse a value that is not one of the shop's entries, and save nothing" do
        variant = prepared.variants.first

        patch variant_admin_product_preparation_path(product, variant), params: { variant: { edition: "Maid", color: "", scale: variant.scale } }
        follow_redirect!

        expect(alert_text).to eq("Edition: \"Maid\" is not one of the shop's editions. Choose one from the list, or create it in Shopify and read the shop's entries again.")
        expect(variant.reload).to have_attributes(edition: "Regular", locked_fields: [])
        expect(enqueued_jobs).to be_empty
      end

      it "store an entry under its own name, and lock it" do
        variant = prepared.variants.first

        patch variant_admin_product_preparation_path(product, variant), params: { variant: { edition: "deluxe", color: "pink", scale: "s plus" } }

        expect(variant.reload).to have_attributes(edition: "Deluxe", color: "Pink", scale: "S plus")
        expect(variant.locked_fields).to match_array(%w[edition color scale])
      end

      it "say so where the shop's entries have not been read, and refuse nothing for it" do
        ShopReference.delete_all
        variant = prepared.variants.first
        get tab(product)

        expect(page_text).to include("The shop's entries have not been read")
        expect(page.css("select[name^='variant'], [data-controller='combobox']")).to be_empty
        expect(%w[scale edition color].map { |name| page.at_css("input[type='text'][name='variant[#{name}]']")&.[]("value") }).to eq([ variant.scale, "Regular", nil ])

        patch variant_admin_product_preparation_path(product, variant), params: { variant: { edition: "Maid" } }
        expect(variant.reload.edition).to eq("Maid")
      end

      it "are read again from the shop in a job, by a button, and the product is prepared afterwards" do
        prepared

        post references_admin_product_preparation_path(product)
        follow_redirect!
        expect(alert_text).to eq("The app is not connected to the shop yet (docs/SHOPIFY.md), so it cannot read the shop's entries.")
        expect(enqueued_jobs).to be_empty

        with_env(configured) do
          expect { post references_admin_product_preparation_path(product) }.to have_enqueued_job(ShopReferencesJob).with(prepared.id, by: admin.email)
          follow_redirect!
        end
        expect(notice_text).to eq("Reading the shop's entries again… Nothing is written to the shop. The product is prepared again afterwards.")
        expect(prepared.reload.run_requested_at).to be_present
        expect(a_request(:any, /myshopify/)).not_to have_been_made
      end

      it "are read again for a held product without preparing it" do
        Imports::Decisions.new(prepared, by: admin.email).pause

        with_env(configured) do
          expect { post references_admin_product_preparation_path(product) }.to have_enqueued_job(ShopReferencesJob).with(nil, by: admin.email)
        end
        expect(prepared.reload.run_requested_at).to be_nil
      end

      it "are not read by a GET" do
        prepared

        expect { get "#{tab(product)}/references" }.to raise_error(ActionController::RoutingError).or(change { enqueued_jobs.size }.by(0))
        expect(enqueued_jobs).to be_empty
      end
    end

    it "hands a field back" do
      prepared
      patch tab(product), params: { prepared: { character: "Someone Else" } }

      expect { patch unlock_admin_product_preparation_path(product, field: "character") }.to have_enqueued_job(ProductPreparationJob)
      with_model { run_queued }

      expect(prepared.reload).to have_attributes(character: "Messmer", locked_fields: [])

      patch unlock_admin_product_preparation_path(product, field: "state")
      follow_redirect!
      expect(alert_text).to eq("Unknown field.")
    end

    it "finishes a review, and says what stays open" do
      stub_openai_pipeline(
        "product_analysis" => analysis(franchise: "Bloodborne", concerns: [ "Check the weapon." ]),
        "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Bloodborne", "confidence" => "high" }))
      )
      prepared = prepare(listing(franchise: nil)).prepared
      product = prepared.supplier_product

      patch review_admin_product_preparation_path(product)
      follow_redirect!

      expect(alert_text).to eq("Still open: Franchise not confirmed. These cannot be accepted. See \"What was found\" for what to do.")
      expect(page_text).to include("Accepted by #{admin.email}", "Confirm it on the page \"Franchises\", or choose another one in the field \"Franchise\".")
      expect(prepared.reload.state).to eq("review")

      prepared.franchise.update!(status: "confirmed")
      patch review_admin_product_preparation_path(product, state: "flag"), params: { note: "Price?" }
      expect(prepared.reload).to have_attributes(state: "review", review_note: "Price?")
      patch review_admin_product_preparation_path(product)
      follow_redirect!
      expect(notice_text).to eq("Review finished.")
      expect(prepared.reload.state).to eq("ready")
    end

    # #97: once a person's POST leaves the product ready, the shop is read without a further click.
    describe "the dry run without a click" do
      include ShopifyHelpers

      let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

      def in_review
        prepared
        Imports::Decisions.new(prepared, by: admin.email).flag("Price?")
        expect(prepared.reload.state).to eq("review")
      end

      it "is queued by \"Finish review\" that leaves the product ready, for the person, and by no request to the shop" do
        in_review

        with_env(configured) do
          expect { patch review_admin_product_preparation_path(product) }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
          follow_redirect!
        end

        expect(notice_text).to eq("Review finished. The app is now looking at the shop. Nothing there will change.")
        expect(prepared.reload.state).to eq("ready")
        expect(prepared.shop_push_requests.sole).to have_attributes(dry_run: true, activate: false, maintain: false, requested_by: admin.email, started_at: nil)
        expect(a_request(:any, /myshopify/)).not_to have_been_made
      end

      it "is not queued while something stays open, nor where Shopify is not configured" do
        in_review
        expect { patch review_admin_product_preparation_path(product) }.not_to have_enqueued_job(ShopPreviewJob)
        follow_redirect!
        expect(notice_text).to eq("Review finished.")

        stub_openai_pipeline("product_analysis" => analysis(franchise: "Bloodborne"),
                             "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Bloodborne", "confidence" => "high" })))
        open = with_model { prepare(listing(franchise: nil, external_id: "77", source_url: "https://www.fanaticanimestore.com/another/")).prepared }
        expect(open.open_review_reasons.map { |entry| entry["code"] }).to include("franchise_unconfirmed")
        with_env(configured) do
          expect { patch review_admin_product_preparation_path(open.supplier_product) }.not_to have_enqueued_job(ShopPreviewJob)
        end
        expect(ShopPushRequest.count).to eq(0)
      end

      it "is queued by \"Release\" of a product that is ready, and not by a pause or an exclusion" do
        prepared
        with_env(configured) do
          expect { patch hold_admin_product_preparation_path(product), params: { state: "pause" } }.not_to have_enqueued_job(ShopPreviewJob)
          expect { patch hold_admin_product_preparation_path(product), params: { state: "release" } }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
          follow_redirect!
          expect(notice_text).to eq("Released. The app is now looking at the shop. Nothing there will change.")
          expect { patch hold_admin_product_preparation_path(product), params: { state: "exclude" } }.not_to have_enqueued_job(ShopPreviewJob)
        end
      end

      it "follows a preparation a person queued, once that leaves the product ready, and is asked for once" do
        prepared
        with_env(configured) do
          expect { post run_admin_product_preparation_path(product) }.not_to have_enqueued_job(ShopPreviewJob)
          expect { run_queued }.to have_enqueued_job(ShopPreviewJob).exactly(:once)
          # A second run that changes nothing finds the first request waiting.
          post run_admin_product_preparation_path(product)
          expect { run_queued }.not_to have_enqueued_job(ShopPreviewJob)
        end
        expect(prepared.shop_push_requests.sole).to have_attributes(dry_run: true, requested_by: admin.email)
      end
    end

    it "pauses, excludes and releases" do
      prepared

      patch hold_admin_product_preparation_path(product), params: { state: "pause", note: "Waiting." }
      expect(prepared.reload).to have_attributes(hold: "paused", hold_note: "Waiting.")
      expect { post run_admin_product_preparation_path(product) }.not_to have_enqueued_job(ProductPreparationJob)
      follow_redirect!
      expect(alert_text).to eq("The product is on hold. Release it first.")
      expect { patch tab(product), params: { prepared: { character: "Held" } } }.not_to have_enqueued_job(ProductPreparationJob)

      patch hold_admin_product_preparation_path(product), params: { state: "release" }
      patch hold_admin_product_preparation_path(product), params: { state: "exclude", note: "Not ours." }
      expect(prepared.reload).to have_attributes(state: "excluded", hold: "excluded")
      get tab(product)
      expect(page_text).to include("manual_exclusion", "Not ours.", "Release")

      patch hold_admin_product_preparation_path(product), params: { state: "release" }
      expect(prepared.reload).to have_attributes(state: "ready", hold: nil)

      patch hold_admin_product_preparation_path(product), params: { state: "delete" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "runs chosen steps again, and failed ones" do
      prepared

      expect { post run_admin_product_preparation_path(product), params: { steps: %w[identity nonsense copy] } }
        .to have_enqueued_job(ProductPreparationJob).with(prepared.id, force: %w[identity copy], by: admin.email)

      prepared.steps.find_by(name: "copy").update!(status: "failed", attempts: 3, error: { "class" => "Ai::Error", "message" => "boom" })
      get tab(product)
      expect(page_text).to include("Retry failed steps", "Ai::Error: boom (attempt 3 of 3)")
      # Which instructions the description is written with, and that a corrected one stays.
      expect(page.at_css("#copy-step-hint").text.squish).to eq(
        "\"copy\" writes the English description with the instructions in use, and the translations follow it. " \
        "A description you corrected is locked: running the step leaves it as it is."
      )
      expect(page.at_css("#copy-step-hint a")["href"]).to eq(admin_description_instructions_path)
      expect { post run_admin_product_preparation_path(product, retry: "failed") }.to have_enqueued_job(ProductPreparationJob).with(prepared.id, force: %w[copy], by: admin.email)
    end

    it "shows that it is being prepared, and stops waiting for a request nobody picked up" do
      prepared
      post run_admin_product_preparation_path(product)

      get tab(product)
      expect(page.at_css("[data-controller='refresh']")).to be_present
      expect(page.at_css("fieldset[disabled]")).to be_present

      travel 11.minutes do
        get tab(product)
        expect(page.at_css("[data-controller='refresh']")).to be_nil
        expect(page.at_css("fieldset[disabled]")).to be_nil
      end
    end

    it "says so when another process is working on the product" do
      prepared
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")

      patch tab(product), params: { prepared: { character: "Someone" } }

      follow_redirect!
      expect(alert_text).to eq("The product is being prepared right now. Try again in a moment.")
      expect(prepared.reload.character).to eq("Messmer")
    ensure
      other&.close
    end
  end

  describe "images" do
    let(:product) { listing }

    it "are shown only when approved; an undecided one gets a link and a decision" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "censored_genitals", "Hard to say." ]))
      prepared = prepare(product).prepared
      approved, undecided = prepared.images.to_a

      get tab(product)

      # The approved image is shown in its panel, the strip and the large view (#77, PR 4), at its own addresses only.
      shown = page.css("#images img").map { |image| image["src"] }
      expect(shown).not_to be_empty
      expect(shown - approved.product_image.attributes.values_at("thumbnail_url", "source_url", "original_url").compact).to be_empty
      expect(response.body).not_to include("src=\"#{undecided.product_image.original_url}\"")
      expect(page.css("#images a").map { |link| link["href"] }).to eq([ undecided.product_image.original_url ])
      expect(page_text).to include("1 of 2 approved", "censored genitals – Hard to say.", "1 of 2 images needs your decision.")
      expect(page.css("#images form").map { |form| form["action"][/decision=(\w+)/, 1] }).to eq(%w[exclude approve exclude])

      patch image_admin_product_preparation_path(product, undecided, decision: "approve")
      expect(undecided.reload).to have_attributes(status: "approved", decided_by: admin.email)
      expect(prepared.reload.state).to eq("ready")

      patch image_admin_product_preparation_path(product, undecided, decision: "undo")
      expect(undecided.reload.status).to eq("manual_review")
    end

    it "never offers, and never accepts, the approval of an image that may show a minor; it can be left out" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "possible_minor", "Hard to say." ]))
      prepared = prepare(product).prepared
      image = prepared.images.second

      get tab(product)
      expect(page.css("#images form").map { |form| form["action"][/decision=(\w+)/, 1] }).to eq(%w[exclude exclude])
      expect(page_text).to include("Cannot be approved, only left out.")

      patch image_admin_product_preparation_path(product, image, decision: "approve")
      follow_redirect!
      expect(alert_text).to eq("This image may show a minor in a sexualised way. It can only be left out.")
      expect(image.reload.status).to eq("manual_review")
      expect(prepared.reload.state).to eq("review")

      patch image_admin_product_preparation_path(product, image, decision: "exclude")
      expect(image.reload.status).to eq("excluded")
      expect(prepared.reload.state).to eq("ready")
    end

    it "never offers, and never accepts, the approval of an image the review excluded" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      prepared = prepare(product).prepared
      excluded = prepared.images.second

      get tab(product)
      expect(page.css("#images form").map { |form| form["action"][/decision=(\w+)/, 1] }).to eq(%w[exclude])
      expect(page.css("#images a")).to be_empty

      patch image_admin_product_preparation_path(product, excluded, decision: "approve")
      follow_redirect!
      expect(alert_text).to eq("The image check excluded this image, so it cannot be approved.")
      expect(excluded.reload.status).to eq("excluded")

      patch image_admin_product_preparation_path(product, excluded, decision: "bless")
      expect(response).to have_http_status(:unprocessable_content)
    end

    # Owner, 2026-12-11 (#57): a product the review left few images of waits for a person.
    it "say when the review left only one of them, and finishing the review accepts that" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ]))
      prepared = prepare(product).prepared

      get tab(product)

      expect(page_text).to include(
        "The image check left out 1 of 2 images. 1 can be used. Look at the \"Gallery\". If the images that are left are enough, press \"Finish review\".",
        "few_images_left (image_review) The content review excluded 1 of 2 images; 1 is approved. Look at the images, then accept the finding or exclude the product.",
        "1 of 2 approved",
        "If the review excluded an image and fewer than half of the images, or only one, are approved, the product waits for \"Finish review\"; " \
        "leaving out another one makes it wait again."
      )

      patch review_admin_product_preparation_path(product)
      follow_redirect!

      expect(notice_text).to eq("Review finished.")
      expect(page_text).to include("Accepted by #{admin.email}")
      expect(prepared.reload).to have_attributes(state: "ready", eligibility: "eligible")
    end

    it "keep a product that was excluded for its content excluded, whatever is clicked" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "sexualised_minor" ]))
      prepared = prepare(product).prepared

      patch hold_admin_product_preparation_path(product), params: { state: "release" }
      patch review_admin_product_preparation_path(product)
      patch image_admin_product_preparation_path(product, prepared.images.second, decision: "approve")

      expect(prepared.reload).to have_attributes(state: "excluded", eligibility: "excluded")
      expect(prepared.images.second.reload.status).to eq("excluded")
    end
  end
end
