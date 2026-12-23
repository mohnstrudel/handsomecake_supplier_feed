require "rails_helper"

# The page "Franchises" (docs/IMPORT.md, "Franchises"; #115): the directory
# with, from the latest reading of the shop's references, the category of
# each franchise. A person's category is kept with the franchise.
RSpec.describe "Admin franchises", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let!(:admin) { sign_in_admin }
  let(:logged) { [] }

  before do
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
  end

  def page = Nokogiri::HTML(response.body)
  def row(franchise) = page.at_css("#franchise-#{franchise.id}")
  # A cell without the name it carries for the layout as blocks.
  def cell(franchise, name) = row(franchise).at_css("[data-#{name}]").tap { |node| node.css("[aria-hidden='true']").each(&:remove) }
  def category_cell(franchise) = cell(franchise, "category")
  def shop_cell(franchise) = cell(franchise, "shop")
  def options(node) = node.css("option").map(&:text)
  def shop_requests = WebMock::RequestRegistry.instance.requested_signatures.hash.keys

  # The stand-in shop read into the database: Elden Ring is mostly
  # "Computer Games", the products of Deathnote do not agree.
  def read_shop
    read_shop_references
    WebMock.reset_executed_requests!
    shopify_requests.clear
  end

  # One table in one markup, laid out by the card's width (docs/design/README.md,
  # "The page \"Franchises\""): nothing scrolls sideways.
  describe "the table" do
    before { read_shop }

    it "stays a table for a screen reader whatever the layout, and names its cells where the heading row is out of sight" do
      franchise = create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model", confidence: "medium")
      Franchises::Directory.new.add_alias(franchise, "SakaDays")
      Franchises::Directory.new.add_character(franchise, "Taro Sakamoto", origin: "model")

      get admin_franchises_path

      table = page.at_css("section.card table[role='table']")
      expect(page.at_css("section.card")["class"].split).to include("@container")
      expect(table.css("thead[role='rowgroup'] th[role='columnheader']").map { |heading| heading.text.squish }).to eq([ "Status", "Name and official name", "Category", "In the shop", "Decide" ])
      expect(table.at_css("thead")["class"].split).to include("sr-only", "@5xl:not-sr-only")
      expect(table.css("tbody[role='rowgroup'] > tr").map { |found| found["role"] }.uniq).to eq(%w[row])
      expect(row(franchise).css("> td").map { |found| found["role"] }).to eq(%w[cell] * 5)
      expect(row(franchise).css("[aria-hidden='true']").map { |label| [ label.text, label["class"].split.include?("@5xl:hidden") ] }).to eq([ [ "Category", true ], [ "In the shop", true ] ])
      # No frame that scrolls sideways, and no width in a style attribute.
      expect(page.css(".overflow-x-auto, [style]")).to be_empty

      expect(row(franchise).at_css("[data-status]").text.squish).to eq("proposed model · medium 0 products")
      expect(row(franchise).at_css("[data-known-as]").text.squish).to eq("Known as: SakaDays · Sakamoto Days Characters: Taro Sakamoto")
      expect(row(Franchise.find_by!(name: "Elden Ring")).at_css("[data-products]").text).to eq("0 products")
    end
  end

  describe "the category" do
    before { read_shop }

    let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }
    let(:agreed) { Franchise.find_by!(name: "Elden Ring") }
    let(:split) { Franchise.find_by!(name: "Deathnote") }

    it "shows the shop's own category without a choice, offers the shop's categories where its products do not say, and asks for one with \"Confirm\"" do
      get admin_franchises_path

      expect(category_cell(agreed).text.squish).to eq("Computer Games as the shop's products of it")
      expect(category_cell(agreed).at_css("select")).to be_nil

      form = category_cell(split).at_css("form")
      expect(form["action"]).to eq(admin_franchise_path(split))
      expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
      expect(options(form.at_css("select[name='franchise[category]'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])

      confirm = row(proposed).at_css("form[action='#{confirm_admin_franchise_path(proposed)}']")
      expect(options(confirm.at_css("select[name='category'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])
      expect(confirm.at_css("input[type='submit']")["value"]).to eq("Confirm")
      expect(category_cell(proposed).text.squish).to eq("chosen with “Confirm”")
      # Proposed franchises come first: they hold their products back.
      expect(page.css("tbody tr").first["id"]).to eq("franchise-#{proposed.id}")
      expect(shop_requests).to be_empty
    end

    it "files a franchise under a category of the shop, with who and when, and refuses any other" do
      patch admin_franchise_path(split), params: { franchise: { category: "Computer Games" } }

      expect(split.reload).to have_attributes(category: "Computer Games", category_set_by: admin.email, name: "Deathnote")
      expect(flash[:notice]).to start_with("\"Deathnote\" is filed under \"Computer Games\". A product gets it where the shop's own products of the franchise do not say another")

      get admin_franchises_path
      expect(category_cell(split).at_css("option[selected]").text).to eq("Computer Games")
      expect(category_cell(split).text.squish).to include("chosen by #{admin.email}")

      patch admin_franchise_path(split), params: { franchise: { category: "Board Games" } }
      expect(flash[:alert]).to eq("Category \"Board Games\" is not one of the shop's categories")
      patch admin_franchise_path(split), params: { franchise: { category: "" } }
      expect(flash[:alert]).to eq("Category is missing: choose one of the shop's")
      expect(split.reload.category).to eq("Computer Games")

      patch admin_franchise_path(split), params: { franchise: { category: "Computer Games" } }
      expect(flash[:notice]).to start_with("\"Deathnote\" was filed under \"Computer Games\" already.")
      expect(logged.count { |_level, event, _context| event == "franchise.changed" }).to eq(2)
      expect(shop_requests).to be_empty
    end

    it "renames as before, and a rename does not touch the category" do
      split.update!(category: "Computer Games")

      patch admin_franchise_path(split), params: { franchise: { name: "Death Note", official_name: "", category: "Anime and Manga" } }

      expect(split.reload).to have_attributes(name: "Death Note", category: "Computer Games")
      expect(flash[:notice]).to start_with("Renamed to \"Death Note\".")
    end
  end

  describe "\"Confirm\"" do
    let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }
    let!(:prepared) { create(:prepared_product, franchise: proposed) }

    it "confirms the franchise in the app with its category, and says that the shop has no entry for it: nothing claims it is a franchise of the shop" do
      read_shop

      patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga" }

      expect(proposed.reload).to have_attributes(status: "confirmed", category: "Anime and Manga", category_set_by: admin.email, shopify_metaobject_id: nil)
      expect(flash[:notice]).to start_with(
        "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
        "The app creates none: Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page). " \
        "Create the entry in Shopify (Content, Metaobjects), then read the shop's entries again on a product's page."
      )
      expect(FranchisePush.count).to eq(0)
      expect(flash[:notice]).to include("1 prepared product(s) updated")
      expect(flash[:notice]).not_to include("is a franchise of the shop")
      expect(shop_requests).to be_empty
      expect(enqueued_jobs).to be_empty
    end

    it "asks for the category where the shop's categories are known, and confirms nothing without one or with one the shop does not have" do
      read_shop

      patch confirm_admin_franchise_path(proposed)
      expect(flash[:alert]).to eq("Not confirmed. Choose the category the shop files \"Sakamoto Days\" under: its products get their category and product type from it.")
      patch confirm_admin_franchise_path(proposed), params: { category: "Board Games" }
      expect(flash[:alert]).to eq("Category \"Board Games\" is not one of the shop's categories")

      expect(proposed.reload).to have_attributes(status: "proposed", category: nil)
    end

    it "works as before where the shop was never read: no category is asked for, and the message says what is not known" do
      get admin_franchises_path
      expect(row(proposed).at_css("select[name='category']")).to be_nil
      expect(page.text.squish).to include("The shop's entries were not read yet: its categories and which franchises it has are not known here.")

      patch confirm_admin_franchise_path(proposed)

      expect(proposed.reload).to have_attributes(status: "confirmed", category: nil)
      expect(flash[:notice]).to start_with(
        "\"Sakamoto Days\" is confirmed in the app. Whether the shop has an entry for it is not known here: the shop's entries were not read yet. " \
        "The app creates none: Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page). 1 prepared product(s) updated"
      )
    end

    it "is a plain button while the app creates no entry: no shop's domain, nothing that looks like a write" do
      read_shop

      get admin_franchises_path

      form = row(proposed).at_css("form[data-entry-form]")
      expect(form["action"]).to eq(confirm_admin_franchise_path(proposed))
      expect(form.at_css("input[type='submit']").to_h).to include("value" => "Confirm", "class" => "btn btn-primary btn-sm")
      expect(form.at_css("input[name='shop']")).to be_nil
      expect(page.css(".btn-danger")).to be_empty
      expect(page.text.squish).to include("The app creates none: Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page).")
      expect(shop_cell(proposed).text.squish).to eq("No entry")
    end
  end

  # #115; owner, 2026-12-23: "nach dem Confirm soll ein Push an Shopify
  # erfolgen". The request queues the write; the job checks everything again
  # (spec/jobs/franchise_push_job_spec.rb).
  describe "the franchise's entry in the shop" do
    let(:released) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true" } }
    let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }
    let!(:waiting) { create(:franchise, name: "Kaiju No. 8", status: "confirmed", origin: "manual") }

    around { |example| with_env(released) { example.run } }

    before { read_shop }

    def entry_form(franchise) = row(franchise).at_css("form[data-entry-form]")
    def button(franchise) = entry_form(franchise)&.at_css("button[type='submit']")
    def button_words(franchise) = button(franchise)&.text&.squish
    def jobs = enqueued_jobs.select { |job| job["job_class"] == "FranchisePushJob" }
    def shop_entry(id, name) = ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/#{id}", handle: name.parameterize, name: name,
                                                     name_key: Shopify::References.key(name), data: {}, read_at: Time.current)

    describe "the button" do
      it "names what it does and the shop's domain, carries that domain in its POST, and is the one button of its row that leads to a write" do
        get admin_franchises_path

        form = entry_form(proposed)
        expect(form["action"]).to eq(confirm_admin_franchise_path(proposed))
        expect(form["method"]).to eq("post")
        expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
        expect(button_words(proposed)).to eq("Confirm and create in #{ShopifyHelpers::SHOP}")
        expect(button(proposed)["class"].split).to include("btn", "btn-danger", "btn-sm")
        # The label may wrap in a narrow column; the domain stays in one piece.
        expect(button(proposed).at_css("span.whitespace-nowrap").text).to eq(ShopifyHelpers::SHOP)
        expect(form.at_css("input[type='hidden'][name='shop']")["value"]).to eq(ShopifyHelpers::SHOP)
        expect(form.css("input[name='similar[]']")).to be_empty
        expect(row(proposed).css(".btn-danger").size).to eq(1)

        earlier = entry_form(waiting)
        expect(earlier["action"]).to eq(entry_admin_franchise_path(waiting))
        expect(earlier.at_css("input[name='_method']")).to be_nil
        expect(button_words(waiting)).to eq("Create in #{ShopifyHelpers::SHOP}")
        expect(earlier.at_css("input[name='shop']")["value"]).to eq(ShopifyHelpers::SHOP)
        # A franchise without a category is asked for one with the same button.
        expect(options(earlier.at_css("select[name='category'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])

        # Nothing of the page is a dialog, a GET or a script, and a franchise of the shop has no such button.
        expect(page.css("form[data-entry-form][data-turbo-confirm]")).to be_empty
        expect(entry_form(Franchise.find_by!(name: "Elden Ring"))).to be_nil
        expect(page.css(".btn-danger").size).to eq(2)
        expect(page.text.squish).to include("create the entry in the live shop #{ShopifyHelpers::SHOP}, with the name in the row and nothing else")
        expect(shop_requests).to be_empty
      end

      it "lists the confirmed franchises without an entry directly after the proposed ones" do
        get admin_franchises_path

        expect(page.css("tbody tr").first(3).map { |found| found["id"] }).to eq([ "franchise-#{proposed.id}", "franchise-#{waiting.id}", "franchise-#{Franchise.find_by!(name: 'Deathnote').id}" ])
        expect(shop_cell(waiting).text.squish).to eq("No entry")
        expect(shop_cell(Franchise.find_by!(name: "Re:Zero")).text.squish).to eq("Entry “Re:Zero”")
      end

      it "names the shop's similar entries before the click, and then says \"Not the same\" and carries their IDs" do
        near = shop_entry(901, "Sakamoto Day")
        part = shop_entry(902, "Kaiju")

        get admin_franchises_path

        expect(row(proposed).at_css("[data-similar]").text.squish).to eq(
          "The shop has a similar entry: “Sakamoto Day”. If “Sakamoto Days” is that franchise, choose it under “is the same as …”: nothing is created then."
        )
        expect(button_words(proposed)).to eq("Not the same: confirm and create in #{ShopifyHelpers::SHOP}")
        expect(entry_form(proposed).css("input[name='similar[]']").map { |input| input["value"] }).to eq([ near.shop_id ])
        expect(button_words(waiting)).to eq("Not the same: create in #{ShopifyHelpers::SHOP}")
        expect(entry_form(waiting).css("input[name='similar[]']").map { |input| input["value"] }).to eq([ part.shop_id ])
      end
    end

    describe "\"Confirm\"" do
      it "confirms the franchise at once and queues the creation of its entry, for the person, the franchise and the shop the button named" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP, similar: [ "gid://shopify/Metaobject/901", "901", "javascript:alert(1)" ] }

        push = FranchisePush.sole
        expect(proposed.reload).to have_attributes(status: "confirmed", category: "Anime and Manga", shopify_metaobject_id: nil)
        expect(push).to have_attributes(
          franchise_id: proposed.id, franchise_name: "Sakamoto Days", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP,
          shown_ids: [ "gid://shopify/Metaobject/901" ], status: nil, started_at: nil, finished_at: nil
        )
        expect(jobs.map { |job| job["arguments"] }).to eq([ [ push.id ] ])
        expect(flash[:notice]).to start_with(
          "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". Creating its entry in #{ShopifyHelpers::SHOP}… The row shows what comes of it."
        )
        # The request itself contacts no shop: the job does.
        expect(shop_requests).to be_empty
        expect(logged).to include([ :info, "franchise.entry_requested", { admin: admin.id, franchise: proposed.id, push: push.id } ])
      end

      it "asks for no entry where the POST carries another shop's domain, or none: the franchise is confirmed in the app, and the message says so" do
        [ { shop: "other-shop.myshopify.com" }, {} ].each do |named|
          proposed.update!(status: "proposed")

          patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga" }.merge(named)

          expect(proposed.reload.status).to eq("confirmed")
          expect(flash[:notice]).to start_with(
            "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
            "The app creates none: The button named another shop than the one configured now (#{ShopifyHelpers::SHOP}): look at the row again."
          )
        end
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end

      it "works as before while pushes from the admin interface are not released, or Shopify is not configured: no request, no job, and a true message" do
        { { "SHOPIFY_ADMIN_PUSH_ENABLED" => "" } => "Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page)",
          { "SHOPIFY_ADMIN_TOKEN" => "" } => "Shopify is not configured" }.each do |environment, reason|
          proposed.update!(status: "proposed")

          # with_env takes its keys away again: each case names the whole environment.
          with_env(released.merge(environment)) { patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP } }

          expect(proposed.reload.status).to eq("confirmed")
          expect(flash[:notice]).to start_with(
            "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
            "The app creates none: #{reason}. Create the entry in Shopify (Content, Metaobjects), then read the shop's entries again on a product's page."
          )
        end
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end

      it "asks once for a double click: one open request per franchise" do
        2.times { patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP } }

        expect(FranchisePush.count).to eq(1)
        expect(jobs.size).to eq(1)
        expect(flash[:notice]).to include("Its entry is being created already: the row shows what comes of it.")
        expect { FranchisePush.create!(franchise: proposed, franchise_name: "Sakamoto Days", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP) }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "still asks for the category, and then asks for nothing in the shop either" do
        patch confirm_admin_franchise_path(proposed), params: { shop: ShopifyHelpers::SHOP }

        expect(flash[:alert]).to start_with("Not confirmed. Choose the category")
        expect(proposed.reload.status).to eq("proposed")
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end
    end

    describe "\"Create in …\" for a franchise confirmed before" do
      it "queues the same request, and files the franchise under the category the form carried" do
        post entry_admin_franchise_path(waiting), params: { category: "Computer Games", shop: ShopifyHelpers::SHOP }

        push = FranchisePush.sole
        expect(push).to have_attributes(franchise_id: waiting.id, franchise_name: "Kaiju No. 8", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP, shown_ids: [])
        expect(waiting.reload).to have_attributes(category: "Computer Games", category_set_by: admin.email)
        expect(jobs.map { |job| job["arguments"] }).to eq([ [ push.id ] ])
        expect(flash[:notice]).to eq("Creating the entry of \"Kaiju No. 8\" in #{ShopifyHelpers::SHOP}… The row shows what comes of it.")
        expect(shop_requests).to be_empty
      end

      it "refuses without the shop's domain in the POST, without a category, for a proposed franchise and for one the shop has: nothing is queued or changed" do
        cases = {
          [ waiting, { category: "Computer Games", shop: "other-shop.myshopify.com" } ] => "Not created. The button named another shop than the one configured now (#{ShopifyHelpers::SHOP}): look at the row again.",
          [ waiting, { category: "Computer Games" } ] => "Not created. The button named another shop than the one configured now (#{ShopifyHelpers::SHOP}): look at the row again.",
          [ waiting, { shop: ShopifyHelpers::SHOP } ] => "Not created. Choose the category the shop files \"Kaiju No. 8\" under: its products get their category and product type from it.",
          [ waiting, { category: "Board Games", shop: ShopifyHelpers::SHOP } ] => "Category \"Board Games\" is not one of the shop's categories",
          [ proposed, { category: "Computer Games", shop: ShopifyHelpers::SHOP } ] => "\"Sakamoto Days\" is not confirmed: confirm it first."
        }
        cases.each do |(franchise, values), message|
          post entry_admin_franchise_path(franchise), params: values

          expect(flash[:alert]).to eq(message)
        end
        post entry_admin_franchise_path(Franchise.find_by!(name: "Elden Ring")), params: { shop: ShopifyHelpers::SHOP }
        expect(flash[:notice]).to eq("\"Elden Ring\" has its entry in the shop already.")

        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
        expect(waiting.reload.category).to be_nil
        expect(proposed.reload.status).to eq("proposed")
      end

      it "refuses while pushes from the admin interface are not released, and says how the entry is made then" do
        with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "") { post entry_admin_franchise_path(waiting), params: { category: "Computer Games", shop: ShopifyHelpers::SHOP } }

        expect(flash[:alert]).to eq(
          "Not created. Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page). " \
          "Create the entry in Shopify (Content, Metaobjects), then read the shop's entries again on a product's page."
        )
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty

        with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "") { get admin_franchises_path }
        expect(entry_form(waiting)).to be_nil
        expect(page.css(".btn-danger")).to be_empty
      end

      it "asks once while a request is under way, and again once that one was dropped or broke off" do
        2.times { post entry_admin_franchise_path(waiting), params: { category: "Computer Games", shop: ShopifyHelpers::SHOP } }
        expect(flash[:alert]).to eq("Its entry is being created already: the row shows what comes of it.")
        expect(FranchisePush.count).to eq(1)

        # Never taken up for longer than the wait: it is ended, and can never be taken up afterwards.
        dropped = FranchisePush.sole
        FranchisePush.where(id: dropped.id).update_all(created_at: 11.minutes.ago)
        post entry_admin_franchise_path(waiting), params: { shop: ShopifyHelpers::SHOP }
        expect(dropped.reload).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP)
        expect(dropped.claim!).to be(false)

        # Taken up and never finished: what it sent is not known.
        broken = FranchisePush.unfinished.sole
        FranchisePush.where(id: broken.id).update_all(created_at: 20.minutes.ago, started_at: 11.minutes.ago)
        post entry_admin_franchise_path(waiting), params: { shop: ShopifyHelpers::SHOP }
        expect(broken.reload).to have_attributes(status: "unknown", detail: FranchisePush::NEVER_FINISHED)
        expect(FranchisePush.unfinished.count).to eq(1)
        expect(jobs.size).to eq(3)
      end
    end

    describe "what the row shows of an attempt" do
      attr_reader :shop

      def confirm_and_run(franchise = proposed, **values)
        patch confirm_admin_franchise_path(franchise), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP }.merge(values)
        perform_enqueued_jobs(only: FranchisePushJob)
        get admin_franchises_path
      end

      before do
        @shop = WritableShop.new(self)
        shopify_requests.clear
      end

      it "reloads while the attempt is under way, and offers no second button" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP }
        get admin_franchises_path

        expect(page.at_css("section[data-controller='refresh'][data-refresh-interval-value='4000']")).to be_present
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("creating… for #{admin.email},")
        expect(entry_form(proposed)).to be_nil
      end

      it "says created, by whom and when, and what is left to do in Shopify; the franchise is one of the shop's then" do
        confirm_and_run

        expect(shop.sent("CreateEntry").sole.dig("metaobject", "fields")).to eq([ { "key" => "name", "value" => "Sakamoto Days" } ])
        expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Days” created for #{admin.email},")
          .and end_with("Created in #{ShopifyHelpers::SHOP} with its name alone: add its collection in Shopify, as for the shop's other franchises.")
        expect(entry_form(proposed)).to be_nil
        expect(page.at_css("[data-controller='refresh']")).to be_nil
        expect(proposed.reload.shopify_metaobject_id).to eq(shop.entries.sole["id"])
      end

      it "says already there and linked where the shop had the entry" do
        entry = shop.add_entry("franchise", "Sakamoto Days")

        confirm_and_run

        expect(shop.mutations).to be_empty
        expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Days” already there, linked for #{admin.email},")
        expect(proposed.reload.shopify_metaobject_id).to eq(entry["id"])
      end

      it "says not created and why, and offers to try again" do
        shop.required_fields = %w[collection]

        confirm_and_run

        expect(shop_cell(proposed).text.squish).to start_with("No entry not created for #{admin.email},")
          .and include("A franchise entry needs more than a name (required: collection): create \"Sakamoto Days\" in Shopify (Content, Metaobjects)")
        expect(button_words(proposed)).to eq("Try again in #{ShopifyHelpers::SHOP}")
        expect(entry_form(proposed)["action"]).to eq(entry_admin_franchise_path(proposed))
        expect(shop.mutations).to be_empty
      end

      it "does not stop a person for good at a similar entry the stored reading lacked: the row names it after the first attempt, and the second creates" do
        near = shop.add_entry("franchise", "Sakamoto Day")

        confirm_and_run

        expect(shop.mutations).to be_empty
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("not created: similar entry")
        expect(row(proposed).at_css("[data-similar]").text.squish).to start_with("The shop has a similar entry: “Sakamoto Day”.")
        expect(button_words(proposed)).to eq("Not the same: try again in #{ShopifyHelpers::SHOP}")
        shown = entry_form(proposed).css("input[name='similar[]']").map { |input| input["value"] }
        expect(shown).to eq([ near["id"] ])

        post entry_admin_franchise_path(proposed), params: { shop: ShopifyHelpers::SHOP, similar: shown }
        perform_enqueued_jobs(only: FranchisePushJob)
        get admin_franchises_path

        expect(shop.sent("CreateEntry").size).to eq(1)
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("created")
      end

      it "says that the outcome is not known after a timeout, sends nothing by itself, and links the entry at the next attempt" do
        shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }

        confirm_and_run

        expect(shop_cell(proposed).text.squish).to start_with("No entry not known: look in Shopify for #{admin.email},")
          .and include("whether the shop created it is not known here. Nothing is sent again by itself.")
        expect(button_words(proposed)).to eq("Try again in #{ShopifyHelpers::SHOP}")
        expect(enqueued_jobs).to be_empty

        shop.on("CreateEntry") { }
        post entry_admin_franchise_path(proposed), params: { shop: ShopifyHelpers::SHOP }
        perform_enqueued_jobs(only: FranchisePushJob)
        get admin_franchises_path

        expect(shop.sent("CreateEntry").size).to eq(1)
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("already there, linked")
      end

      it "says what is known of an attempt that never started or never finished" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", shop: ShopifyHelpers::SHOP }
        FranchisePush.update_all(created_at: 11.minutes.ago)
        get admin_franchises_path
        expect(shop_cell(proposed).text.squish).to include("not created: never taken up", FranchisePush::NEVER_TAKEN_UP)
        expect(button_words(proposed)).to eq("Try again in #{ShopifyHelpers::SHOP}")

        FranchisePush.update_all(started_at: 11.minutes.ago)
        get admin_franchises_path
        expect(shop_cell(proposed).text.squish).to include("not known: look in Shopify", FranchisePush::NEVER_FINISHED)
        expect(page.at_css("[data-controller='refresh']")).to be_nil
      end

      it "says that a rename changed the directory only, where the entry was created under the earlier name" do
        confirm_and_run
        patch admin_franchise_path(proposed), params: { franchise: { name: "Sakamoto Days!", official_name: "" } }
        patch admin_franchise_path(proposed), params: { franchise: { name: "Sakamoto", official_name: "" } }
        get admin_franchises_path

        expect(shop.mutations.map(&:first)).to eq(%w[CreateEntry])
        expect(shop_cell(proposed).text.squish).to end_with("The shop's entry is called “Sakamoto Days”: rename it in Shopify. A rename here changes the directory only.")
        # The link holds by the entry's ID, whatever the names are.
        expect(Shopify::References.new.franchise_entry(proposed.reload).shop_id).to eq(shop.entries.sole["id"])
      end

      it "says before a merge that the entry the app created stays in the shop" do
        confirm_and_run

        expect(row(proposed).at_css("form[action='#{merge_admin_franchise_path(proposed)}']")["data-turbo-confirm"]).to eq(
          "Make \"Sakamoto Days\" a spelling of the chosen franchise? Its products go over. Its entry in the shop stays there: remove it in Shopify if it is not needed. This cannot be undone."
        )
        expect(row(waiting).at_css("form[action='#{merge_admin_franchise_path(waiting)}']")["data-turbo-confirm"]).not_to include("Its entry in the shop")
      end
    end
  end
end
