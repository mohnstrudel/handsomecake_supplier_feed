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

  # The review of #111, step 5: what a person has to do is never folded.
  it "says in sight that the products of a proposed franchise wait, and what is to be done after the red button" do
    read_shop
    in_sight = -> { page.at_css("main").dup.tap { |main| main.css("details").each(&:remove) }.text.squish }

    get admin_franchises_path
    expect(in_sight.call).to include("The products of a franchise the AI proposed wait in review until you confirm it, rename it, or say that it is one the shop already has.")
    expect(in_sight.call).not_to include("Afterwards add its collection in Shopify")

    with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) { get admin_franchises_path }
    expect(in_sight.call).to include("Afterwards add its collection in Shopify, as for the shop's other franchises.")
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
      expect(table.css("thead[role='rowgroup'] th[role='columnheader']").map { |heading| heading.text.squish }).to eq([ "Status", "Name and official name", "Category", "Main or side", "In the shop", "Decide" ])
      expect(table.at_css("thead")["class"].split).to include("sr-only", "@5xl:not-sr-only")
      expect(table.css("tbody[role='rowgroup'] > tr").map { |found| found["role"] }.uniq).to eq(%w[row])
      expect(row(franchise).css("> td").map { |found| found["role"] }).to eq(%w[cell] * 6)
      expect(row(franchise).css("[aria-hidden='true']").map { |label| [ label.text, label["class"].split.include?("@5xl:hidden") ] }).to eq([ [ "Category", true ], [ "Main or side", true ], [ "In the shop", true ] ])
      # No frame that scrolls sideways, and no width in a style attribute.
      expect(page.css(".overflow-x-auto, [style]")).to be_empty

      expect(row(franchise).at_css("[data-status]").text.squish).to eq("proposed model · medium 0 products")
      expect(row(franchise).at_css("[data-known-as]").text.squish).to eq("Known as: SakaDays · Sakamoto Days Characters: Taro Sakamoto")
      expect(row(Franchise.find_by!(name: "Elden Ring")).at_css("[data-products]").text).to eq("0 products")
    end
  end

  # Every row offers every other franchise (#151): the page has the list once, and options_controller.js fills a row's select from it.
  describe "the franchises a row can be merged into" do
    def merge_select(franchise) = row(franchise).at_css("form[action='#{merge_admin_franchise_path(franchise)}'] select[name='target_id']")
    def offered = page.css("table[data-controller='options'] > template[data-options-target='template'] option")

    it "stand on the page once, in the order of the rows, however many rows there are" do
      franchises = Array.new(3) { |index| create(:franchise, name: "Made Up Saga #{index}") }
      get admin_franchises_path
      expect(offered.map { |option| [ option["value"], option.text ] }).to eq(page.css("tbody tr").map { |found| [ found["id"].delete_prefix("franchise-"), found.at_css("input[name='franchise[name]']")["value"] ] })
      expect(offered.map(&:text)).to match_array(franchises.map(&:name))
      expect(page.css("option[selected]")).to be_empty
      few = page.css("option").size

      17.times { |index| create(:franchise, name: "Another Saga #{index}") }
      get admin_franchises_path
      expect(offered.size).to eq(20)
      # One more in the list and one more "is the same as …" for each further row.
      expect(page.css("option").size).to eq(few + (2 * 17))
    end

    it "are filled in when a person comes to the row's select, which names itself and the franchise to leave out" do
      franchises = Array.new(2) { |index| create(:franchise, name: "Made Up Saga #{index}") }
      get admin_franchises_path

      franchises.each do |franchise|
        select = merge_select(franchise)
        expect(select.css("option").map { |option| [ option["value"], option.text ] }).to eq([ [ "", "is the same as …" ] ])
        expect(select["data-action"].split).to eq([ "focus->options#fill", "keydown->options#fill", "pointerdown->options#fill" ])
        expect(select["data-options-except-param"]).to eq(franchise.id.to_s)
        expect(select["aria-label"]).to eq("The franchise it belongs to")
        # refresh_controller.js puts the focus back by the ID: the filled select has other words than the page's new one.
        expect(select["id"]).to eq("merge-#{franchise.id}")
      end
      expect(page.css("[id]").map { |node| node["id"] }.tally.select { |_id, count| count > 1 }).to be_empty
    end

    it "are none for a franchise that is alone, which has nothing to be merged into" do
      alone = create(:franchise, name: "Made Up Saga")
      get admin_franchises_path
      expect(merge_select(alone)).to be_nil
    end

    it "is asked for where nothing was chosen, as before" do
      alone, = Array.new(2) { |index| create(:franchise, name: "Made Up Saga #{index}") }
      post merge_admin_franchise_path(alone), params: { target_id: "" }
      expect(flash[:alert]).to eq("Choose the franchise it belongs to.")
      expect(Franchise.count).to eq(2)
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

  # Main or side (#121; docs/IMPORT.md, "Main and side"): a person says of
  # each franchise which it is, in one form for the whole table.
  describe "main or side" do
    before { read_shop }

    let(:elden) { Franchise.find_by!(name: "Elden Ring") }
    let(:death) { Franchise.find_by!(name: "Deathnote") }
    let(:rezero) { Franchise.find_by!(name: "Re:Zero") }

    def standing_cell(franchise) = cell(franchise, "standing")
    def radios(franchise) = standing_cell(franchise).css("input[type='radio']")
    def checked(franchise) = radios(franchise).select { |radio| radio["checked"] }.map { |radio| radio["value"] }
    # The table's form as a browser sends it: the choices, and what the page showed for each row (its standing then, "" where nobody had sorted it).
    def save_sorting(standing, shown: standing.keys.to_h { |id| [ id, Franchise.find_by(id: id)&.standing.to_s ] })
      patch sorting_admin_franchises_path, params: { standing: standing, shown: shown }
    end

    def counted(franchise, number) = ShopReference.find_by!(shop_id: franchise.shopify_metaobject_id).then { |entry| entry.update!(data: entry.data.merge("categories" => { "Anime and Manga" => number })) }

    it "offers two radio buttons per row that name the table's one form, whose one button saves them all" do
      get admin_franchises_path

      form = page.at_css("form#sorting-form[data-sorting-form]")
      expect([ form["action"], form["method"], form.at_css("input[name='_method']")["value"] ]).to eq([ sorting_admin_franchises_path, "post", "patch" ])
      expect(form.css("input[type='submit']").map { |button| button["value"] }).to eq([ "Save the sorting" ])
      # The form holds its button and nothing a row could miss: every radio button names it.
      expect(form.css("input[type='radio']")).to be_empty
      [ elden, death, rezero ].each do |franchise|
        expect(radios(franchise).map { |radio| [ radio["name"], radio["value"], radio["form"] ] })
          .to eq([ [ "standing[#{franchise.id}]", "main", "sorting-form" ], [ "standing[#{franchise.id}]", "side", "sorting-form" ] ])
        expect(standing_cell(franchise).css("label").map { |label| label.text.squish }).to eq(%w[Main Side])
        expect(standing_cell(franchise).at_css("fieldset legend").text.squish).to eq("Main or side: #{franchise.name}")
      end
      expect(shop_requests).to be_empty
    end

    it "sends with each row what the page shows for it: nothing where nobody sorted it, never the proposal" do
      counted(elden, 5)
      Franchises::Directory.new.set_standing(death, "side", by: admin.email)

      get admin_franchises_path

      sent = [ elden, death, rezero ].map { |franchise| standing_cell(franchise).css("input[type='hidden']").map { |field| [ field["name"], field["value"].to_s, field["form"] ] } }
      expect(sent).to eq([ [ [ "shown[#{elden.id}]", "", "sorting-form" ] ], [ [ "shown[#{death.id}]", "side", "sorting-form" ] ], [ [ "shown[#{rezero.id}]", "", "sorting-form" ] ] ])
      expect(checked(elden)).to eq(%w[main])
      expect(page.at_css("#sorting-form").parent.text.squish).to include("Saves the rows you changed, and the proposal of each row that is not sorted yet. Nothing is sent to the shop.")
    end

    # What the sorting is used for (Imports::Automation::Spacing): true in each of the three situations.
    it "says whether the scheduled run keeps the distance now, and what to do" do
      def use = page.at_css("#sorting [data-sorting-use]").text.squish
      rule = "a side product after 3 main products, or a day after the last side one"

      get admin_franchises_path
      expect(use).to eq("No franchise is main yet, so the scheduled run keeps no distance between products. Mark at least one franchise as main and save: from then on it creates #{rule}.")

      Franchises::Directory.new.set_standing(elden, "main", by: admin.email)
      get admin_franchises_path
      waited = " A side product that waited 14 days is no longer created by itself, also if you sort its franchise as main afterwards: " \
               "open these products in Shop import and push each, exclude it, or mark that product itself as main."
      resting = ->(why) { "The scheduled run creates no products by itself at the moment (#{why}), so the sorting changes nothing yet. Once it does, it creates #{rule}.#{waited}" }
      expect(use).to eq(resting.call("its stage creates none"))
      with_env("IMPORT_AUTOMATION" => "dry_run") { get admin_franchises_path }
      expect(use).to eq(resting.call("its stage creates none"))

      FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES.each do |stage|
        # A stage that creates drafts, and still nothing is created: no shop named, or another shop than the configured one.
        with_env("IMPORT_AUTOMATION" => stage) { get admin_franchises_path }
        expect(use).to eq(resting.call("no shop is named for its writes"))
        with_environment("IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_SHOP" => "another-shop.myshopify.com", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP) { get admin_franchises_path }
        expect(use).to eq(resting.call("no shop is named for its writes"))

        released = { "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP }
        # Without a start date there is no product to create.
        with_environment(released) { get admin_franchises_path }
        expect(use).to eq(resting.call("the first day of new listings is not set"))

        with_environment(released.merge("IMPORT_AUTOMATION_SINCE" => "2026-12-10")) do
          get admin_franchises_path
          expect(use).to eq("The scheduled run uses the sorting: it creates #{rule}.#{waited}")
          expect(page.at_css("#sorting [data-sorting-use] a")["href"]).to eq(admin_imports_path(draft: "side_waited_out"))

          # An administrator stopped the run's writes.
          stop = AutomationStop.stop!(by: admin.email)
          get admin_franchises_path
          expect(use).to eq(resting.call("an administrator stopped its writes"))
          stop.release!(by: admin.email)
          get admin_franchises_path
          expect(use).to start_with("The scheduled run uses the sorting:")
        end
      end
    end

    it "preselects a proposal for a franchise nobody sorted, from the shop's number of products, and says that it is a hint" do
      counted(elden, 5)
      counted(death, 4)
      unknown = create(:franchise, name: "Sakamoto Days", status: "confirmed")

      get admin_franchises_path

      expect([ elden, death, unknown ].map { |franchise| checked(franchise) }).to eq([ %w[main], %w[side], %w[side] ])
      expect(standing_cell(elden).at_css("[data-not-sorted]").text.squish).to eq("not sorted")
      expect(standing_cell(elden).at_css("[data-proposal]").text.squish).to eq("Proposed: main. The shop has 5 products of it.")
      expect(standing_cell(death).at_css("[data-proposal]").text.squish).to eq("Proposed: side. The shop has 4 products of it.")
      expect(standing_cell(unknown).at_css("[data-proposal]").text.squish).to eq("Proposed: side. The shop's products of it are not known here.")
      expect(page.at_css("[data-sorting] [data-unsorted]").text.squish).to eq(
        "4 franchises are not sorted yet. The table preselects a proposal for each: main where the shop has 5 or more products of the franchise, otherwise side. " \
        "The number is a hint only: correct each row, then save."
      )
      expect(page.at_css("[data-sorting] [data-sorted-with-confirm]")).to be_nil
      # A proposal is shown, never stored.
      expect(Franchise.where.not(standing: nil)).to be_empty
    end

    # A proposed franchise has no radio buttons of the table's form: its "Confirm" sorts it. The sentence counts what the form can save.
    it "counts as not sorted only what the table's form can save, so that the sentence goes once it was saved" do
      proposed = create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model")

      get admin_franchises_path
      expect(radios(proposed)).to be_empty
      expect(page.at_css("[data-sorting] [data-unsorted]").text.squish).to start_with("3 franchises are not sorted yet.")
      expect(page.at_css("[data-sorting] [data-sorted-with-confirm]").text.squish).to eq("1 proposed franchise gets main or side with its “Confirm” button, not with this form.")

      # The page as it is, saved as it is.
      sent = page.css("input[type='radio'][form='sorting-form']").select { |radio| radio["checked"] }.to_h { |radio| [ radio["name"][/\d+/], radio["value"] ] }
      shown = page.css("input[type='hidden'][form='sorting-form']").to_h { |field| [ field["name"][/\d+/], field["value"].to_s ] }
      patch sorting_admin_franchises_path, params: { standing: sent, shown: shown }
      expect(flash[:notice]).to eq("Saved the sorting of 3 franchises. Now: 0 franchises main, 3 side. 1 franchise not sorted yet: it counts as side until you sort it.")

      get admin_franchises_path
      expect(page.at_css("[data-sorting] [data-unsorted]")).to be_nil
      expect(page.at_css("[data-sorting] [data-sorted-with-confirm]").text.squish).to start_with("1 proposed franchise gets")
      create(:franchise, name: "Kaiju No. 8", status: "proposed", origin: "model")
      get admin_franchises_path
      expect(page.at_css("[data-sorting] [data-sorted-with-confirm]").text.squish).to eq("2 proposed franchises get main or side with their “Confirm” button, not with this form.")

      # A proposed franchise that has a person's word already (it took it over in a merge) is not counted, and its "Confirm" preselects that word.
      Franchises::Directory.new.set_standing(proposed, "main", by: admin.email)
      get admin_franchises_path
      expect(page.at_css("[data-sorting] [data-sorted-with-confirm]").text.squish).to start_with("1 proposed franchise gets")
      expect(row(proposed).css("[data-confirm-standing] input[type='radio']").select { |radio| radio["checked"] }.map { |radio| radio["value"] }).to eq(%w[main])
    end

    it "saves every franchise the form named in one go, with who and when, and says how the list stands" do
      prepared = create(:prepared_product, franchise: elden, state: "ready")
      before = prepared.attributes

      save_sorting({ elden.id => "main", death.id => "side", rezero.id => "side" })

      expect(response).to redirect_to(admin_franchises_path)
      expect(flash[:notice]).to eq("Saved the sorting of 3 franchises. Now: 1 franchise main, 2 side.")
      expect([ elden, death, rezero ].map { |franchise| franchise.reload.standing }).to eq(%w[main side side])
      expect(elden).to have_attributes(standing_set_by: admin.email, standing_set_at: be_within(1.minute).of(Time.current))
      # Nothing but the directory: no product changes, no decision, no job, no request.
      expect(prepared.reload.attributes).to eq(before)
      expect([ ImportDecision.count, FranchisePush.count, enqueued_jobs.size ]).to eq([ 0, 0, 0 ])
      expect(shop_requests).to be_empty
      expect(logged.select { |_level, event, _context| event == "franchise.sorted" }.map(&:last)).to eq([ { admin: admin.id, franchises: 3, changed: 3, kept: 0 } ])

      get admin_franchises_path
      expect([ elden, death, rezero ].map { |franchise| checked(franchise) }).to eq([ %w[main], %w[side], %w[side] ])
      expect(standing_cell(elden).at_css("[data-sorted-by]").text.squish).to start_with("chosen by #{admin.email},")
      expect(standing_cell(elden).at_css("[data-not-sorted], [data-proposal]")).to be_nil
      expect(page.at_css("[data-sorting] [data-unsorted]")).to be_nil
    end

    it "keeps who sorted a franchise where a later save names the same, and names what is left to sort" do
      save_sorting({ elden.id => "main" })
      expect(flash[:notice]).to eq("Saved the sorting of 1 franchise. Now: 1 franchise main, 0 side. 2 franchises not sorted yet: they count as side until you sort them.")
      at = elden.reload.standing_set_at

      save_sorting({ elden.id => "main" })
      expect(flash[:notice]).to eq("Nothing was changed: the sorting is as it was (1 franchise main, 0 side). 2 franchises not sorted yet: they count as side until you sort them.")
      expect(elden.reload.standing_set_at).to eq(at)

      save_sorting({ death.id => "side" })
      expect(flash[:notice]).to end_with("1 franchise not sorted yet: it counts as side until you sort it.")
    end

    # Two administrators at the page: a save writes what its person changed, and never puts back what the other saved meanwhile.
    describe "from a page that was loaded before somebody else saved" do
      let(:other) { "ben@example.com" }

      it "leaves the rows alone the person did not change, and says of an unsorted row somebody sorted meanwhile that it was left" do
        Franchises::Directory.new.set_standing(elden, "main", by: other)
        page_showed = { elden.id => "main", death.id => "", rezero.id => "" }
        # Meanwhile: Elden Ring becomes side, Deathnote is sorted as main.
        Franchises::Directory.new.set_standing(elden, "side", by: other)
        Franchises::Directory.new.set_standing(death, "main", by: other)

        # The old page: Elden Ring main as shown, the two unsorted rows with their proposal "side".
        save_sorting({ elden.id => "main", death.id => "side", rezero.id => "side" }, shown: page_showed)

        expect([ elden, death, rezero ].map { |franchise| franchise.reload.then { |found| [ found.standing, found.standing_set_by ] } })
          .to eq([ [ "side", other ], [ "main", other ], [ "side", admin.email ] ])
        expect(flash[:notice]).to eq(
          "Saved the sorting of 1 franchise. Now: 1 franchise main, 2 side. Somebody else sorted \"Deathnote\" (main) while this page was open: it was left as it is. " \
          "Change it now if you mean to."
        )
        expect(logged.select { |_level, event, _context| event == "franchise.sorted" }.map(&:last)).to eq([ { admin: admin.id, franchises: 3, changed: 1, kept: 1 } ])
      end

      it "names several rows that were left, and says so where nothing else was changed" do
        page_showed = { elden.id => "", death.id => "" }
        Franchises::Directory.new.set_standing(elden, "main", by: other)
        Franchises::Directory.new.set_standing(death, "main", by: other)

        save_sorting({ elden.id => "side", death.id => "side" }, shown: page_showed)

        expect(flash[:notice]).to eq(
          "Nothing was changed: the sorting is as it was (2 franchises main, 0 side). 1 franchise not sorted yet: it counts as side until you sort it. " \
          "Somebody else sorted \"Deathnote\" (main) and \"Elden Ring\" (main) while this page was open: they were left as they are. Change them now if you mean to."
        )
      end

      it "writes a row the person changed themselves, whatever happened to it meanwhile" do
        Franchises::Directory.new.set_standing(elden, "main", by: other)
        page_showed = { elden.id => "main" }
        Franchises::Directory.new.set_standing(elden, "side", by: other)
        Franchises::Directory.new.set_standing(elden, "main", by: other)

        save_sorting({ elden.id => "side" }, shown: page_showed)

        expect(elden.reload).to have_attributes(standing: "side", standing_set_by: admin.email)
      end

      it "saves nothing for a form that does not say what its page showed, or says something a page never shows, and asks to load the page again" do
        stale = "Nothing was saved: this page was loaded before the form could tell what you changed. Load the page again, choose main or side, then save."
        [ {}, { shown: { elden.id => "" } }, { shown: "main" }, { shown: { elden.id => "", death.id => "both" } } ].each do |more|
          patch sorting_admin_franchises_path, params: { standing: { elden.id => "main", death.id => "side" } }.merge(more)
          expect(flash[:alert]).to eq(stale)
        end
        expect(Franchise.where.not(standing: nil)).to be_empty
        expect(logged.map { |_level, event, _context| event }).not_to include("franchise.sorted")
      end
    end

    it "saves nothing where a value is neither main nor side, or the form named no franchise, and says what to do" do
      patch sorting_admin_franchises_path, params: { standing: { elden.id => "main", death.id => "both", rezero.id => "" } }
      expect(flash[:alert]).to eq("Nothing was saved. Choose main or side for \"Deathnote\" and \"Re:Zero\", then save again.")

      [ {}, { standing: "main" }, { standing: { "x" => "main" } } ].each do |params|
        patch sorting_admin_franchises_path, params: params
        expect(flash[:alert]).to eq("Nothing was saved: the form named no franchise. Load the page again, choose main or side, then save.")
      end
      expect(Franchise.where.not(standing: nil)).to be_empty
      expect(logged.map { |_level, event, _context| event }).not_to include("franchise.sorted")
    end

    it "lists what nobody sorted before what is sorted" do
      save_sorting({ death.id => "main", elden.id => "side" })
      get admin_franchises_path

      expect(page.css("tbody tr").map { |found| found["id"] }).to eq([ rezero, death, elden ].map { |franchise| "franchise-#{franchise.id}" })
    end

    # A merge (#121): the remaining franchise keeps its own word; where it has none, it takes the merged one's; and the message says which holds.
    describe "when a franchise becomes a spelling of another" do
      let(:directory) { Franchises::Directory.new }
      let!(:proposed) { create(:franchise, name: "Elden Rings", status: "proposed", origin: "model") }

      def merge_into(target)
        post merge_admin_franchise_path(proposed), params: { target_id: target.id }
        flash[:notice]
      end

      it "says that the remaining franchise stays what it is where the two were sorted differently, and where to change it" do
        directory.set_standing(proposed, "main", by: admin.email)
        directory.set_standing(elden, "side", by: "ben@example.com")

        expect(merge_into(elden)).to eq(
          "\"Elden Rings\" is now a spelling of \"Elden Ring\". \"Elden Ring\" stays a side franchise: \"Elden Rings\" was sorted as main, " \
          "and its products count as side now. Change that in the column \"Main or side\" if you mean otherwise."
        )
        expect(elden.reload).to have_attributes(standing: "side", standing_set_by: "ben@example.com")
      end

      it "says so the other way round too" do
        directory.set_standing(proposed, "side", by: admin.email)
        directory.set_standing(elden, "main", by: "ben@example.com")

        expect(merge_into(elden)).to include("\"Elden Ring\" stays a main franchise: \"Elden Rings\" was sorted as side, and its products count as main now.")
      end

      it "gives a remaining franchise nobody sorted the merged one's word, and says so" do
        directory.set_standing(proposed, "main", by: "ben@example.com")

        expect(merge_into(elden)).to eq("\"Elden Rings\" is now a spelling of \"Elden Ring\". \"Elden Ring\" was not sorted and is a main franchise now, as \"Elden Rings\" was.")
        expect(elden.reload).to have_attributes(standing: "main", standing_set_by: "ben@example.com")
        expect(Imports::Standing.any_main?).to be(true)
      end

      it "says nothing of main or side where the two agree, or the merged franchise was not sorted" do
        directory.set_standing(elden, "main", by: admin.email)
        expect(merge_into(elden)).to eq("\"Elden Rings\" is now a spelling of \"Elden Ring\".")

        again = create(:franchise, name: "Elden Ringz", status: "proposed", origin: "model", standing: "main", standing_set_by: admin.email, standing_set_at: Time.current)
        post merge_admin_franchise_path(again), params: { target_id: elden.id }
        expect(flash[:notice]).to eq("\"Elden Ringz\" is now a spelling of \"Elden Ring\".")
      end
    end

    it "repeats the button below a long table, for the same form" do
      get admin_franchises_path
      expect(page.css("input[type='submit'][value='Save the sorting']").size).to eq(1)

      6.times { |index| create(:franchise, name: "Further #{index}") }
      get admin_franchises_path
      expect(page.css("input[type='submit'][value='Save the sorting']").map { |button| button["form"] }).to eq([ nil, "sorting-form" ])
    end

    describe "with \"Confirm\"" do
      let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }

      def confirm_form = row(proposed).at_css("form[action='#{confirm_admin_franchise_path(proposed)}']")

      it "asks for main or side beside the category, side preselected, and leaves the row out of the table's form" do
        get admin_franchises_path

        asked = confirm_form.css("[data-confirm-standing] input[type='radio']")
        expect(asked.map { |radio| [ radio["name"], radio["value"], radio["checked"].present?, radio["form"] ] }).to eq([ [ "standing", "main", false, nil ], [ "standing", "side", true, nil ] ])
        expect(confirm_form.css("[data-confirm-standing] label").map { |label| label.text.squish }).to eq([ "Main franchise", "Side franchise" ])
        expect(standing_cell(proposed).text.squish).to eq("chosen with “Confirm”")
        expect(radios(proposed)).to be_empty
      end

      it "confirms with the standing a person chose, and says it" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", standing: "main" }

        expect(proposed.reload).to have_attributes(status: "confirmed", standing: "main", standing_set_by: admin.email)
        expect(flash[:notice]).to start_with("\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\", as a main franchise. ")
      end

      it "confirms a page loaded before the button asked, and leaves the franchise not sorted; refuses a value that is neither" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga", standing: "both" }
        expect(flash[:alert]).to eq("Not confirmed. Choose main or side for \"Sakamoto Days\", then press the button again.")
        expect(proposed.reload).to have_attributes(status: "proposed", standing: nil, category: nil)

        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga" }
        expect(proposed.reload).to have_attributes(status: "confirmed", standing: nil)
        expect(flash[:notice]).to start_with("\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". ")

        get admin_franchises_path
        expect(checked(proposed)).to eq(%w[side])
        expect(standing_cell(proposed).at_css("[data-not-sorted]")).to be_present
      end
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
        "The app creates none now: the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED). " \
        "Create the entry in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\"."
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
        "\"Sakamoto Days\" is confirmed in the app. The app has not read the shop's entries yet, so it does not know whether the shop has one for it. " \
        "The app creates none now: the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED). 1 prepared product(s) updated"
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
      expect(page.text.squish).to include("The app creates none: the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED). " \
                                          "Create the entry in Shopify (Content, Metaobjects), then open a product's page and press “Read the shop's entries again”.")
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
    let(:off) { "the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED)" }
    let(:by_hand) { "Create the entry in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\"." }

    around { |example| with_env(released) { example.run } }

    before { read_shop }

    def entry_form(franchise) = row(franchise).at_css("form[data-entry-form]")
    def same_form(franchise) = row(franchise).at_css("form[data-same-form]")
    def button(franchise) = entry_form(franchise)&.at_css("button[type='submit']")
    def button_words(franchise) = button(franchise)&.text&.squish
    def jobs = enqueued_jobs.select { |job| job["job_class"] == "FranchisePushJob" }
    def shop_entry(id, name, data: {}) = ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/#{id}", handle: name.parameterize, name: name,
                                                               name_key: Shopify::References.key(name), data: data, read_at: Time.current)

    # What the row's button carries, as the browser sends it: the page is
    # loaded, and the hidden fields of the row's form are read.
    def carried(franchise, **more)
      get admin_franchises_path
      entry_form(franchise).css("input[type='hidden']").reject { |input| input["name"] == "_method" }.to_h { |input| [ input["name"].to_sym, input["value"] ] }.merge(more)
    end

    describe "the button" do
      it "names what it creates and the shop's domain, carries both in its POST, and is the one button of its row that leads to a write" do
        get admin_franchises_path

        form = entry_form(proposed)
        expect(form["action"]).to eq(confirm_admin_franchise_path(proposed))
        expect(form["method"]).to eq("post")
        expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
        # The name that is created stands on the button: not what is typed into the field beside it and not saved.
        expect(button_words(proposed)).to eq("Confirm and create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
        expect(button(proposed)["class"].split).to include("btn", "btn-danger", "btn-sm", "max-w-full", "flex-wrap", "whitespace-normal")
        # The label wraps in a narrow column, and a long domain breaks inside the button instead of spilling out of it.
        expect(button(proposed).css("span").map { |span| [ span.text, span["class"].split ] }).to eq(
          [ [ "Confirm and create “Sakamoto Days” in", %w[min-w-0 break-words] ], [ ShopifyHelpers::SHOP, %w[min-w-0 break-all] ] ]
        )
        expect(form.at_css("input[type='hidden'][name='shop']")["value"]).to eq(ShopifyHelpers::SHOP)
        expect(form.at_css("input[type='hidden'][name='name']")["value"]).to eq("Sakamoto Days")
        expect(form.at_css("input[type='hidden'][name='seen']")["value"]).to match(/\A\h{32}\z/)
        expect(row(proposed).css(".btn-danger").size).to eq(1)

        earlier = entry_form(waiting)
        expect(earlier["action"]).to eq(entry_admin_franchise_path(waiting))
        expect(earlier.at_css("input[name='_method']")).to be_nil
        expect(button_words(waiting)).to eq("Create “Kaiju No. 8” in #{ShopifyHelpers::SHOP}")
        expect(earlier.at_css("input[name='shop']")["value"]).to eq(ShopifyHelpers::SHOP)
        expect(earlier.at_css("input[name='name']")["value"]).to eq("Kaiju No. 8")
        # A franchise without a category is asked for one with the same button.
        expect(options(earlier.at_css("select[name='category'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])

        # Nothing of the page is a dialog, a GET or a script, and a franchise of the shop has no such button.
        expect(page.css("form[data-entry-form][data-turbo-confirm]")).to be_empty
        expect(entry_form(Franchise.find_by!(name: "Elden Ring"))).to be_nil
        expect(page.css(".btn-danger").size).to eq(2)
        expect(page.text.squish).to include("The red button of a row creates the entry in the live shop #{ShopifyHelpers::SHOP}, with the name the button shows and nothing else")
        # No two fields of the page share an id.
        expect(page.css("[id]").map { |node| node["id"] }.tally.select { |_id, count| count > 1 }).to be_empty
        expect(shop_requests).to be_empty
      end

      it "lists the confirmed franchises without an entry directly after the proposed ones" do
        get admin_franchises_path

        expect(page.css("tbody tr").first(3).map { |found| found["id"] }).to eq([ "franchise-#{proposed.id}", "franchise-#{waiting.id}", "franchise-#{Franchise.find_by!(name: 'Deathnote').id}" ])
        expect(shop_cell(waiting).text.squish).to eq("No entry")
        expect(shop_cell(Franchise.find_by!(name: "Re:Zero")).text.squish).to eq("Entry “Re:Zero”")
      end

      it "names the shop's similar entries before the click, offers to say which one it is, and then says \"Not the same\"" do
        shop_entry(901, "Sakamoto Day")
        shop_entry(902, "Kaiju")

        get admin_franchises_path

        expect(row(proposed).at_css("[data-similar]").text.squish).to eq(
          "The shop has an entry with a similar name: “Sakamoto Day”. It is “Sakamoto Day” " \
          "Then “Sakamoto Days” is confirmed and belongs to that entry. Nothing is created, and nothing is sent to the shop."
        )
        expect(same_form(proposed)["action"]).to eq(same_admin_franchise_path(proposed))
        expect(same_form(proposed).at_css("input[type='hidden'][name='entry_id']")["value"]).to eq("gid://shopify/Metaobject/901")
        expect(same_form(proposed).css(".btn-danger")).to be_empty
        expect(button_words(proposed)).to eq("Not the same: confirm and create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
        expect(button_words(waiting)).to eq("Not the same: create “Kaiju No. 8” in #{ShopifyHelpers::SHOP}")
        expect(row(waiting).at_css("[data-similar]").text.squish).to include("Then “Kaiju No. 8” belongs to that entry.")
        # What the button carries of them is a digest of what the row named, which differs with them.
        expect(entry_form(proposed).at_css("input[name='seen']")["value"]).not_to eq(entry_form(Franchise.find_by!(name: "Deathnote"))&.at_css("input[name='seen']")&.[]("value"))
        expect(entry_form(proposed).css("input[name='similar[]']")).to be_empty
      end

      # Review of #115: with more similar entries than a form would list, the person's word still holds.
      it "names a long list of similar entries behind \"and … more\", lets one be chosen, and its button carries all of them" do
        entries = (1..60).map { |number| shop_entry(900 + number, "Sakamoto Days #{number}") }

        get admin_franchises_path

        similar = row(proposed).at_css("[data-similar]")
        expect(similar.at_css("p").text.squish).to eq("The shop has entries with a similar name: #{(1..6).map { |number| "“Sakamoto Days #{number}”" }.join(', ')}")
        expect(similar.at_css("details summary").text).to eq("and 54 more")
        expect(similar.at_css("details p").text).to include("“Sakamoto Days 7”", "“Sakamoto Days 60”")
        expect(options(same_form(proposed).at_css("select[name='entry_id'][required]")).size).to eq(61)
        expect(same_form(proposed).at_css("input[type='submit']")["value"]).to eq("It is this one")

        patch confirm_admin_franchise_path(proposed), params: carried(proposed, category: "Anime and Manga")

        expect(FranchisePush.sole.shown_ids).to match_array(entries.map(&:shop_id))
      end
    end

    describe "\"Confirm\"" do
      it "confirms the franchise at once and queues the creation of its entry, for the person, the franchise and the shop the button named" do
        near = shop_entry(901, "Sakamoto Day")

        patch confirm_admin_franchise_path(proposed), params: carried(proposed, category: "Anime and Manga", similar: [ "gid://shopify/Metaobject/55", "javascript:alert(1)" ])

        push = FranchisePush.sole
        expect(proposed.reload).to have_attributes(status: "confirmed", category: "Anime and Manga", shopify_metaobject_id: nil)
        # The similar entries are the ones the row named, as the server knows them: a list in the POST is not taken.
        expect(push).to have_attributes(
          franchise_id: proposed.id, franchise_name: "Sakamoto Days", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP,
          shown_ids: [ near.shop_id ], status: nil, started_at: nil, finished_at: nil
        )
        expect(jobs.map { |job| job["arguments"] }).to eq([ [ push.id ] ])
        expect(flash[:notice]).to start_with(
          "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". Creating its entry in #{ShopifyHelpers::SHOP}… The row shows what comes of it."
        )
        # The request itself contacts no shop: the job does.
        expect(shop_requests).to be_empty
        expect(logged).to include([ :info, "franchise.entry_requested", { admin: admin.id, franchise: proposed.id, push: push.id } ])
      end

      it "asks for no entry where the button named another shop, another name or other similar entries than the row has now: the franchise is confirmed in the app, and the message says which" do
        cases = {
          { shop: "other-shop.myshopify.com" } => "the button named the shop other-shop.myshopify.com, and the app is connected to #{ShopifyHelpers::SHOP} now. Look at the row again.",
          { name: "Sakamoto Day" } => "the button named \"Sakamoto Day\", and the franchise is called \"Sakamoto Days\" now. Look at the row again.",
          { seen: "0" * 32 } => "the shop's similar entries are not the ones the row named when the page was loaded. Look at the row again."
        }
        cases.each do |changed, reason|
          proposed.update!(status: "proposed")

          patch confirm_admin_franchise_path(proposed), params: carried(proposed, category: "Anime and Manga").merge(changed)

          expect(proposed.reload.status).to eq("confirmed")
          expect(flash[:notice]).to start_with(
            "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
            "The app creates none now: #{reason}"
          )
        end
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end

      # Review of #115: the page was loaded while the switch was off, so its plain "Confirm" named no shop.
      it "says truthfully why it creates no entry where the page was loaded before the app could create entries" do
        patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga" }

        expect(proposed.reload.status).to eq("confirmed")
        expect(flash[:notice]).to start_with(
          "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
          "The app creates none now: the button you pressed did not name the shop, because the page was loaded before the app could create entries. The row now has the button that does."
        )
        expect(flash[:notice]).not_to include("another shop")
        expect(FranchisePush.count).to eq(0)

        get admin_franchises_path
        expect(button_words(proposed)).to eq("Create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
      end

      it "works as before while pushes from the admin interface are not released, or Shopify is not configured: no request, no job, and a true message" do
        params = carried(proposed, category: "Anime and Manga")
        { { "SHOPIFY_ADMIN_PUSH_ENABLED" => "" } => off, { "SHOPIFY_ADMIN_TOKEN" => "" } => "the app is not connected to a shop" }.each do |environment, reason|
          proposed.update!(status: "proposed")

          # with_env takes its keys away again: each case names the whole environment.
          with_env(released.merge(environment)) { patch confirm_admin_franchise_path(proposed), params: params }

          expect(proposed.reload.status).to eq("confirmed")
          expect(flash[:notice]).to start_with(
            "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has. " \
            "The app creates none now: #{reason}. #{by_hand}"
          )
        end
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end

      it "asks once for a double click: one open request per franchise" do
        params = carried(proposed, category: "Anime and Manga")
        2.times { patch confirm_admin_franchise_path(proposed), params: params }

        expect(FranchisePush.count).to eq(1)
        expect(jobs.size).to eq(1)
        expect(flash[:notice]).to include("Its entry is being created already: the row shows what comes of it.")
        expect { FranchisePush.create!(franchise: proposed, franchise_name: "Sakamoto Days", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP) }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "still asks for the category, and then asks for nothing in the shop either" do
        patch confirm_admin_franchise_path(proposed), params: carried(proposed)

        expect(flash[:alert]).to start_with("Not confirmed. Choose the category")
        expect(proposed.reload.status).to eq("proposed")
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end
    end

    describe "\"Create … in …\" for a franchise confirmed before" do
      it "queues the same request, and files the franchise under the category the form carried" do
        post entry_admin_franchise_path(waiting), params: carried(waiting, category: "Computer Games")

        push = FranchisePush.sole
        expect(push).to have_attributes(franchise_id: waiting.id, franchise_name: "Kaiju No. 8", requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP, shown_ids: [])
        expect(waiting.reload).to have_attributes(category: "Computer Games", category_set_by: admin.email)
        expect(jobs.map { |job| job["arguments"] }).to eq([ [ push.id ] ])
        expect(flash[:notice]).to eq("Creating the entry \"Kaiju No. 8\" in #{ShopifyHelpers::SHOP}… The row shows what comes of it.")
        expect(shop_requests).to be_empty
      end

      it "refuses where the button named another shop, none, another name or other similar entries, without a category, for a proposed franchise and for one the shop has: nothing is queued or changed" do
        named = carried(waiting)
        cases = {
          [ waiting, named.merge(category: "Computer Games", shop: "other-shop.myshopify.com") ] => "Not created: the button named the shop other-shop.myshopify.com, and the app is connected to #{ShopifyHelpers::SHOP} now. Look at the row again.",
          [ waiting, named.merge(category: "Computer Games").except(:shop) ] => "Not created: the button you pressed did not name the shop, because the page was loaded before the app could create entries. The row now has the button that does.",
          [ waiting, named.merge(category: "Computer Games", name: "Kaiju") ] => "Not created: the button named \"Kaiju\", and the franchise is called \"Kaiju No. 8\" now. Look at the row again.",
          [ waiting, named.merge(category: "Computer Games").except(:name) ] => "Not created: the button named \"\", and the franchise is called \"Kaiju No. 8\" now. Look at the row again.",
          [ waiting, named.merge(category: "Computer Games", seen: "f" * 32) ] => "Not created: the shop's similar entries are not the ones the row named when the page was loaded. Look at the row again.",
          [ waiting, named ] => "Not created. Choose the category the shop files \"Kaiju No. 8\" under: its products get their category and product type from it.",
          [ waiting, named.merge(category: "Board Games") ] => "Category \"Board Games\" is not one of the shop's categories",
          [ proposed, named.merge(category: "Computer Games", name: "Sakamoto Days") ] => "\"Sakamoto Days\" is not confirmed: confirm it first."
        }
        cases.each do |(franchise, values), message|
          post entry_admin_franchise_path(franchise), params: values

          expect(flash[:alert]).to eq(message)
        end
        post entry_admin_franchise_path(Franchise.find_by!(name: "Elden Ring")), params: named
        expect(flash[:notice]).to eq("\"Elden Ring\" has its entry in the shop already.")

        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
        expect(waiting.reload.category).to be_nil
        expect(proposed.reload.status).to eq("proposed")
      end

      it "refuses while pushes from the admin interface are not released, and says how the entry is made then" do
        params = carried(waiting, category: "Computer Games")
        with_env(released.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "")) { post entry_admin_franchise_path(waiting), params: params }

        expect(flash[:alert]).to eq("Not created: #{off}. #{by_hand}")
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty

        with_env(released.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "")) { get admin_franchises_path }
        expect(entry_form(waiting)).to be_nil
        expect(page.css(".btn-danger")).to be_empty
      end

      it "asks once while a request is under way, and again once that one was dropped or broke off" do
        params = carried(waiting, category: "Computer Games")
        2.times { post entry_admin_franchise_path(waiting), params: params }
        expect(flash[:alert]).to eq("Its entry is being created already: the row shows what comes of it.")
        expect(FranchisePush.count).to eq(1)

        # Never taken up for longer than the wait: it is ended, and can never be taken up afterwards.
        dropped = FranchisePush.sole
        FranchisePush.where(id: dropped.id).update_all(created_at: 11.minutes.ago)
        post entry_admin_franchise_path(waiting), params: params
        expect(dropped.reload).to have_attributes(status: "failed", detail: FranchisePush::NEVER_TAKEN_UP)
        expect(dropped.claim!).to be(false)

        # Taken up and never finished: what it sent is not known.
        broken = FranchisePush.unfinished.sole
        FranchisePush.where(id: broken.id).update_all(created_at: 20.minutes.ago, started_at: 11.minutes.ago)
        post entry_admin_franchise_path(waiting), params: params
        expect(broken.reload).to have_attributes(status: "unknown", detail: FranchisePush::NEVER_FINISHED)
        expect(FranchisePush.unfinished.count).to eq(1)
        expect(jobs.size).to eq(3)
      end
    end

    # Review of #115: from the click to the outcome the franchise stays what the button named.
    # A rename, a merge and the request for an entry take the franchise's
    # row lock, and look only once they hold it: what another request did
    # first is seen. The other request is played by what happens right
    # before the lock is granted.
    describe "the franchise's row lock" do
      def before_the_lock
        done = false
        allow_any_instance_of(Franchise).to receive(:lock!).and_wrap_original do |original, *arguments|
          yield(original.receiver) unless done
          done = true
          original.call(*arguments)
        end
      end

      it "refuses a rename where a request for the entry came first" do
        before_the_lock { |franchise| FranchisePush.create!(franchise: franchise, franchise_name: franchise.name, requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP) }

        patch admin_franchise_path(waiting), params: { franchise: { name: "Kaiju Number Eight", official_name: "" } }

        expect(flash[:alert]).to eq("The entry of \"Kaiju No. 8\" is being created in the shop right now. Wait until its row shows what came of it, then rename it.")
        expect(waiting.reload.name).to eq("Kaiju No. 8")
      end

      it "asks for no entry under the name the button named where a rename came first" do
        waiting.update!(category: "Anime and Manga")
        params = carried(waiting)
        before_the_lock { |franchise| Franchise.where(id: franchise.id).update_all(name: "Kaiju Number Eight") }

        post entry_admin_franchise_path(waiting), params: params

        expect(flash[:alert]).to eq("Not created: the button named \"Kaiju No. 8\", and the franchise is called \"Kaiju Number Eight\" now. Look at the row again.")
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end
    end

    describe "while an attempt is under way" do
      let(:elden) { Franchise.find_by!(name: "Elden Ring") }

      before { post entry_admin_franchise_path(waiting), params: carried(waiting, category: "Computer Games") }

      it "refuses a rename, with a sentence that says what to wait for, and allows it once the row shows what came of it" do
        patch admin_franchise_path(waiting), params: { franchise: { name: "Kaiju Number Eight", official_name: "Kaiju No. 8: The Series" } }

        expect(flash[:alert]).to eq("The entry of \"Kaiju No. 8\" is being created in the shop right now. Wait until its row shows what came of it, then rename it.")
        expect(waiting.reload).to have_attributes(name: "Kaiju No. 8", official_name: nil)
        expect(Franchises::Directory.new.find("Kaiju Number Eight")).to be_nil

        # The category is no part of what is created, and stays a person's to change.
        patch admin_franchise_path(waiting), params: { franchise: { category: "Anime and Manga" } }
        expect(waiting.reload.category).to eq("Anime and Manga")

        FranchisePush.sole.finish!(Franchises::ShopEntry.result("failed", "The request failed. Nothing was sent."))
        patch admin_franchise_path(waiting), params: { franchise: { name: "Kaiju Number Eight", official_name: "" } }
        expect(waiting.reload.name).to eq("Kaiju Number Eight")
      end

      it "refuses a merge of the franchise into another, and of another into it" do
        post merge_admin_franchise_path(waiting), params: { target_id: elden.id }
        expect(flash[:alert]).to eq("The entry of \"Kaiju No. 8\" is being created in the shop right now. Wait until its row shows what came of it, then merge them.")
        post merge_admin_franchise_path(proposed), params: { target_id: waiting.id }
        expect(flash[:alert]).to eq("The entry of \"Kaiju No. 8\" is being created in the shop right now. Wait until its row shows what came of it, then merge them.")

        expect(Franchise.where(id: [ waiting.id, proposed.id ]).count).to eq(2)
        expect(FranchisePush.sole.franchise_id).to eq(waiting.id)

        # Other franchises are merged as ever.
        post merge_admin_franchise_path(proposed), params: { target_id: elden.id }
        expect(flash[:notice]).to start_with("\"Sakamoto Days\" is now a spelling of \"Elden Ring\".")
      end

      it "holds a request that is being worked on, and lets go of one nobody is at work on any more" do
        FranchisePush.sole.claim!
        patch admin_franchise_path(waiting), params: { franchise: { name: "Kaiju Number Eight", official_name: "" } }
        expect(waiting.reload.name).to eq("Kaiju No. 8")

        FranchisePush.update_all(created_at: 30.minutes.ago, started_at: 11.minutes.ago)
        patch admin_franchise_path(waiting), params: { franchise: { name: "Kaiju Number Eight", official_name: "" } }
        expect(waiting.reload.name).to eq("Kaiju Number Eight")
      end
    end

    describe "what the row shows of an attempt" do
      attr_reader :shop

      def confirm_and_run(franchise = proposed, **values)
        patch confirm_admin_franchise_path(franchise), params: carried(franchise, category: "Anime and Manga").merge(values)
        perform_enqueued_jobs(only: FranchisePushJob)
        get admin_franchises_path
      end

      def try_again(franchise = proposed)
        post entry_admin_franchise_path(franchise), params: carried(franchise)
        perform_enqueued_jobs(only: FranchisePushJob)
        get admin_franchises_path
      end

      # The page as it is read once the owner switched pushes off again. with_env takes its keys away: they are put back.
      def with_switch_off
        with_env(released.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "")) { yield }
      ensure
        released.each { |key, value| ENV[key] = value }
      end

      before do
        @shop = WritableShop.new(self)
        shopify_requests.clear
      end

      it "reloads while the attempt is under way, and offers no second button" do
        patch confirm_admin_franchise_path(proposed), params: carried(proposed, category: "Anime and Manga")
        get admin_franchises_path

        section = page.at_css("section[data-controller='refresh'][data-refresh-interval-value='4000']")
        expect(section).to be_present
        # Review of #115: the reload leaves a row alone that a person is at. A field of the card marks its form as changed, and every field of a row is in a form.
        expect(section["data-action"]).to eq("input->refresh#changed change->refresh#changed")
        # A radio button of "Main or side" names the table's one form (form=), which a browser gives as the field's form (#121).
        outside = section.css("input:not([type='hidden']), select").reject { |field| field.ancestors("form").any? }
        expect(outside.map { |field| [ field["type"], field["form"] ] }.uniq).to eq([ %w[radio sorting-form] ])
        expect(section.at_css("form#sorting-form")).to be_present
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("creating… for #{admin.email},")
        expect(entry_form(proposed)).to be_nil
        expect(same_form(proposed)).to be_nil

        FranchisePush.sole.finish!(Franchises::ShopEntry.result("failed", "The request failed. Nothing was sent."))
        get admin_franchises_path
        expect(page.at_css("section.card").to_h.keys).not_to include("data-controller", "data-action")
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

      it "says not created and why, in words that name no code, and offers to try again" do
        shop.required_fields = %w[collection]

        confirm_and_run

        expect(shop_cell(proposed).text.squish).to start_with("No entry not created for #{admin.email},")
          .and end_with("The shop wants more than a name for a new franchise (it requires: collection), and the app fills in the name only. " \
                        "Create \"Sakamoto Days\" in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\". Nothing was sent.")
        expect(button_words(proposed)).to eq("Try again: create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
        expect(entry_form(proposed)["action"]).to eq(entry_admin_franchise_path(proposed))
        expect(shop.mutations).to be_empty
      end

      it "does not stop a person for good at a similar entry the stored reading lacked: the row names it after the first attempt, and the second creates" do
        shop.add_entry("franchise", "Sakamoto Day")

        confirm_and_run

        expect(shop.mutations).to be_empty
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("not created: similar entry")
        expect(shop_cell(proposed).text.squish).to end_with("The shop has an entry with a similar name that the page had not shown yet: \"Sakamoto Day\". Nothing was sent.")
        expect(row(proposed).at_css("[data-similar]").text.squish).to start_with("The shop has an entry with a similar name: “Sakamoto Day”.")
        expect(button_words(proposed)).to eq("Not the same: create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")

        try_again

        expect(shop.sent("CreateEntry").size).to eq(1)
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("created")
      end

      # Review of #115: the row offers what is true. The entry only the attempt's reading found is in no list of the page.
      it "lets a person say that the similar entry the attempt found is the franchise: linked, nothing created, nothing sent" do
        near = shop.add_entry("franchise", "Sakamoto Day")
        confirm_and_run
        expect(options(row(proposed).at_css("form[action='#{merge_admin_franchise_path(proposed)}'] select"))).not_to include("Sakamoto Day")
        offered = options(page.at_css("template[data-options-target='template']"))
        expect(offered).to include("Sakamoto Days")
        expect(offered).not_to include("Sakamoto Day")
        expect(same_form(proposed).at_css("button").text.squish).to eq("It is “Sakamoto Day”")
        shopify_requests.clear

        post same_admin_franchise_path(proposed), params: { entry_id: same_form(proposed).at_css("input[name='entry_id']")["value"] }

        expect(flash[:notice]).to start_with("\"Sakamoto Days\" is linked to the shop's entry \"Sakamoto Day\". Nothing was sent to the shop.")
        expect(proposed.reload).to have_attributes(shopify_metaobject_id: near["id"], status: "confirmed")
        expect(Shopify::References.new.franchise_entry(proposed)).to have_attributes(shop_id: near["id"], name: "Sakamoto Day", handle: "sakamoto-day", data: { "created_by_import" => false })
        expect(Franchises::Directory.new.find("Sakamoto Day")).to eq(proposed)
        expect(shopify_requests).to be_empty
        expect(shop.mutations).to be_empty
        expect(jobs).to be_empty
        expect(logged).to include([ :info, "franchise.entry_linked", { admin: admin.id, franchise: proposed.id, entry: near["id"] } ])

        get admin_franchises_path
        # The attempt that stopped at the similar entry is no news any more.
        expect(shop_cell(proposed).text.squish).to eq("Entry “Sakamoto Day”")
        expect(entry_form(proposed)).to be_nil
      end

      it "says that the outcome is not known after a timeout, sends nothing by itself, and links the entry at the next attempt" do
        shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }

        confirm_and_run

        expect(shop_cell(proposed).text.squish).to start_with("No entry not known: look in Shopify for #{admin.email},")
          .and include("so the app does not know whether the shop created it. Nothing is sent again by itself. Look in Shopify (Content, Metaobjects) whether the entry is there.")
        expect(shop_cell(proposed).at_css("[data-hint]").text).to eq("\"Try again\" is safe: it reads the shop first, and links the entry if it is there.")
        expect(button_words(proposed)).to eq("Try again: create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
        expect(enqueued_jobs).to be_empty

        shop.on("CreateEntry") { }
        try_again

        expect(shop.sent("CreateEntry").size).to eq(1)
        expect(shop_cell(proposed).at_css("[data-attempt]").text.squish).to start_with("already there, linked")
      end

      it "says what is known of an attempt that never started or never finished" do
        patch confirm_admin_franchise_path(proposed), params: carried(proposed, category: "Anime and Manga")
        FranchisePush.update_all(created_at: 11.minutes.ago)
        get admin_franchises_path
        expect(shop_cell(proposed).text.squish).to include("not created: never taken up", FranchisePush::NEVER_TAKEN_UP)
        expect(shop_cell(proposed).at_css("[data-hint]")).to be_nil
        expect(button_words(proposed)).to eq("Try again: create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")

        FranchisePush.update_all(started_at: 11.minutes.ago)
        get admin_franchises_path
        expect(shop_cell(proposed).text.squish).to include("not known: look in Shopify", FranchisePush::NEVER_FINISHED)
        expect(shop_cell(proposed).at_css("[data-hint]").text).to start_with("\"Try again\" is safe")
        expect(page.at_css("[data-controller='refresh']")).to be_nil
      end

      # Review of #115: a stored sentence names no button, and the row says what holds now.
      describe "read later, when something else holds" do
        it "names no button that is gone where the switch is off by now: after a similar entry, and after an outcome that is not known" do
          shop.add_entry("franchise", "Sakamoto Day")
          confirm_and_run
          with_switch_off { get admin_franchises_path }

          expect(page.css(".btn-danger")).to be_empty
          expect(entry_form(proposed)).to be_nil
          expect(row(proposed).text).not_to match(/the button|Not the same|Try again/i)
          expect(shop_cell(proposed).text.squish).to end_with("that the page had not shown yet: \"Sakamoto Day\". Nothing was sent.")
          # What a person can still do without the app writing: say that it is that entry.
          expect(same_form(proposed).at_css("button").text.squish).to eq("It is “Sakamoto Day”")
          expect(page.text.squish).to include("The app creates none: #{off}.")

          FranchisePush.delete_all
          shop.entries.clear
          shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }
          try_again
          with_switch_off { get admin_franchises_path }

          expect(shop_cell(proposed).at_css("[data-hint]").text).to eq("If it is there, open a product's page and press \"Read the shop's entries again\": it is linked then.")
          expect(row(proposed).text).not_to include("Try again")
        end

        it "shows the entry, and no \"not known\", once a person made the entry by hand and the shop was read again" do
          shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }
          confirm_and_run
          expect(shop_cell(proposed).text).to include("not known: look in Shopify")
          made = shop_entry(950, "Sakamoto Days")
          proposed.update!(shopify_metaobject_id: made.shop_id)

          get admin_franchises_path

          expect(shop_cell(proposed).text.squish).to eq("Entry “Sakamoto Days”")
          expect(shop_cell(proposed).at_css("[data-attempt]")).to be_nil
        end

        it "keeps \"not known\" where a later reading shows the entry under another name" do
          shop.respond("PushEntry", status: 500, body: "")
          confirm_and_run
          ShopReference.find_by!(shop_id: proposed.reload.shopify_metaobject_id).update!(data: {}, name: "Sakamoto Daze", name_key: Shopify::References.key("Sakamoto Daze"))

          get admin_franchises_path

          expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Daze” not known: look in Shopify for #{admin.email},")
          expect(shop_cell(proposed).text).not_to include("A later reading")
        end

        it "shows nothing of an attempt that created the entry once a person forgot the link to it" do
          confirm_and_run
          expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Days” created for #{admin.email},")
          # The entry was deleted in Shopify, and the shop was read again.
          ShopReference.where(shop_id: proposed.reload.shopify_metaobject_id).delete_all
          post unlink_admin_franchise_path(proposed)

          get admin_franchises_path

          expect(shop_cell(proposed).text.squish).to eq("No entry")
          expect(shop_cell(proposed).at_css("[data-attempt]")).to be_nil
          expect(button_words(proposed)).to eq("Create “Sakamoto Days” in #{ShopifyHelpers::SHOP}")
        end

        it "says that a later reading shows the entry, where the read-back had failed and the shop was read since" do
          shop.respond("PushEntry", status: 500, body: "")
          confirm_and_run
          expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Days” not known: look in Shopify for #{admin.email},")
            .and end_with("The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).")

          # The next reading of the shop's entries brings the row itself: it is no longer the one the attempt added.
          ShopReference.find_by!(shop_id: proposed.reload.shopify_metaobject_id).update!(data: {})
          get admin_franchises_path

          expect(shop_cell(proposed).text.squish).to start_with("Entry “Sakamoto Days” Created for #{admin.email},").and end_with("A later reading of the shop shows it.")
          expect(shop_cell(proposed).text).not_to include("not known")
        end
      end

      it "says that a rename changed this list only, where the entry was created under the earlier name" do
        confirm_and_run
        patch admin_franchise_path(proposed), params: { franchise: { name: "Sakamoto Days!", official_name: "" } }
        patch admin_franchise_path(proposed), params: { franchise: { name: "Sakamoto", official_name: "" } }
        get admin_franchises_path

        expect(shop.mutations.map(&:first)).to eq(%w[CreateEntry])
        expect(shop_cell(proposed).text.squish).to end_with("The shop's entry is called “Sakamoto Days”: rename it in Shopify. A rename here changes this list only.")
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

    # Review of #115: "that is it", by a button that writes nothing to the shop.
    describe "\"It is …\"" do
      let(:elden) { Franchise.find_by!(name: "Elden Ring") }

      it "makes the franchise a spelling of the franchise the similar entry belongs to, as \"is the same as …\" does" do
        nightreign = create(:franchise, name: "Elden Ring Nightreign", status: "proposed", origin: "model")
        prepared = create(:prepared_product, franchise: nightreign)
        get admin_franchises_path
        expect(same_form(nightreign).at_css("button").text.squish).to eq("It is “Elden Ring”")

        post same_admin_franchise_path(nightreign), params: { entry_id: elden.shopify_metaobject_id }

        expect(flash[:notice]).to start_with("\"Elden Ring Nightreign\" is now a spelling of \"Elden Ring\", which has the shop's entry \"Elden Ring\". Nothing was sent to the shop.")
        expect(Franchise.find_by(id: nightreign.id)).to be_nil
        expect(Franchises::Directory.new.find("Elden Ring Nightreign")).to eq(elden)
        expect(prepared.reload.franchise_id).to eq(elden.id)
        expect(shop_requests).to be_empty
        expect(jobs).to be_empty
      end

      it "links the entry a person chose among those the row names, and confirms the franchise by that word" do
        shop_entry(901, "Sakamoto Day")
        chosen = shop_entry(902, "Sakamoto Days Movie")
        get admin_franchises_path
        expect(same_form(proposed).css("select[name='entry_id'] option").map { |option| [ option.text, option["value"].to_s ] }).to eq(
          [ [ "It is …", "" ], [ "Sakamoto Day", "gid://shopify/Metaobject/901" ], [ "Sakamoto Days Movie", chosen.shop_id ] ]
        )
        expect(same_form(proposed).at_css("input[type='submit']")["value"]).to eq("It is this one")

        post same_admin_franchise_path(proposed), params: { entry_id: chosen.shop_id }

        expect(flash[:notice]).to eq("\"Sakamoto Days\" is linked to the shop's entry \"Sakamoto Days Movie\". Nothing was sent to the shop.")
        expect(proposed.reload).to have_attributes(status: "confirmed", shopify_metaobject_id: chosen.shop_id)
        expect(Franchises::Directory.new.find("Sakamoto Days Movie")).to eq(proposed)
        expect(logged).to include([ :info, "franchise.entry_linked", { admin: admin.id, franchise: proposed.id, entry: chosen.shop_id } ])
        expect(shop_requests).to be_empty
        expect(jobs).to be_empty
        expect(FranchisePush.count).to eq(0)
      end

      it "takes the franchise the entry is linked to, whatever that franchise is called in the list" do
        entry = shop_entry(903, "Sakamoto Days Anime")
        other = create(:franchise, name: "SD (anime)", status: "confirmed", origin: "manual", shopify_metaobject_id: entry.shop_id)

        post same_admin_franchise_path(proposed), params: { entry_id: entry.shop_id }

        expect(flash[:notice]).to eq("\"Sakamoto Days\" is now a spelling of \"SD (anime)\", which has the shop's entry \"Sakamoto Days Anime\". Nothing was sent to the shop.")
        expect(Franchise.find_by(id: proposed.id)).to be_nil
        expect(Franchise.where(shopify_metaobject_id: entry.shop_id)).to contain_exactly(other)
      end

      it "takes the franchise of the list that has the entry's name, where none is linked to the entry yet" do
        entry = shop_entry(901, "Sakamoto Day")
        named = create(:franchise, name: "Sakamoto Day", status: "confirmed", origin: "manual")

        post same_admin_franchise_path(proposed), params: { entry_id: entry.shop_id }

        expect(flash[:notice]).to eq("\"Sakamoto Days\" is now a spelling of \"Sakamoto Day\", which has the shop's entry \"Sakamoto Day\". Nothing was sent to the shop.")
        expect(Franchise.find_by(id: proposed.id)).to be_nil
        expect(Franchises::Directory.new.find("Sakamoto Days")).to eq(named)
        expect(Franchise.where(shopify_metaobject_id: entry.shop_id)).to be_empty
      end

      it "links nothing while the app does not know the shop's list of franchises, and says what to press" do
        FranchisePush.create!(franchise: waiting, franchise_name: waiting.name, requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP, status: "similar", detail: "Similar.",
                              started_at: Time.current, finished_at: Time.current, similar_entries: [ { "id" => "gid://shopify/Metaobject/905", "name" => "Kaiju No. 8 Film" } ])
        ShopReference.where(kind: "metafield_definition").delete_all

        post same_admin_franchise_path(waiting), params: { entry_id: "gid://shopify/Metaobject/905" }

        expect(flash[:alert]).to eq("The app does not know the shop's list of franchises right now. Open a product's page and press \"Read the shop's entries again\", then try again.")
        expect(waiting.reload.shopify_metaobject_id).to be_nil
        expect(ShopReference.where(shop_id: "gid://shopify/Metaobject/905")).to be_empty
      end

      it "takes only an entry the row names, and nothing for a franchise that has its entry" do
        post same_admin_franchise_path(proposed), params: { entry_id: elden.shopify_metaobject_id }
        expect(flash[:alert]).to eq("The row of \"Sakamoto Days\" no longer names that entry of the shop. Look at the row again.")
        post same_admin_franchise_path(proposed), params: {}
        expect(flash[:alert]).to start_with("The row of \"Sakamoto Days\" no longer names that entry")
        expect(proposed.reload).to have_attributes(status: "proposed", shopify_metaobject_id: nil)

        post same_admin_franchise_path(elden), params: { entry_id: "gid://shopify/Metaobject/102" }
        expect(flash[:notice]).to eq("\"Elden Ring\" has its entry in the shop already.")
        expect(elden.reload.shopify_metaobject_id).to eq("gid://shopify/Metaobject/101")
      end

      it "waits for an attempt that is under way" do
        near = shop_entry(901, "Sakamoto Day")
        params = carried(proposed, category: "Anime and Manga")
        patch confirm_admin_franchise_path(proposed), params: params

        post same_admin_franchise_path(proposed), params: { entry_id: near.shop_id }

        expect(flash[:alert]).to eq("The entry of \"Sakamoto Days\" is being created in the shop right now. Wait until its row shows what came of it, then try again.")
        expect(proposed.reload.shopify_metaobject_id).to be_nil
      end

      # Review of #115: an entry the shop has under a spelling of the franchise was shown as "No entry".
      it "shows an entry the shop has under a spelling of the franchise, and links it instead of offering a creation" do
        spelled = shop_entry(960, "Kaijuu 8-gou")
        Franchises::Directory.new.add_alias(waiting, "Kaijuu 8-gou")

        get admin_franchises_path

        expect(shop_cell(waiting).text.squish).to eq("Not linked yet The shop has “Kaijuu 8-gou”, a spelling of it.")
        expect(row(waiting).at_css("[data-similar]").text.squish).to start_with("The shop has “Kaijuu 8-gou”, which this list knows as a spelling of “Kaiju No. 8”.")
        expect(same_form(waiting).at_css("button").text.squish).to eq("It is “Kaijuu 8-gou”")
        # A creation would link that entry: there is nothing to create, and no red button.
        expect(entry_form(waiting)).to be_nil
        expect(row(waiting).css(".btn-danger")).to be_empty

        post same_admin_franchise_path(waiting), params: { entry_id: spelled.shop_id }

        expect(waiting.reload.shopify_metaobject_id).to eq(spelled.shop_id)
        expect(ShopReference.where(shop_id: spelled.shop_id).count).to eq(1)
        get admin_franchises_path
        expect(shop_cell(waiting).text.squish).to eq("Entry “Kaijuu 8-gou”")
      end
    end

    # Review of #115: an entry that was linked and then deleted in Shopify.
    describe "a franchise linked to an entry the shop no longer has" do
      let(:gone) { create(:franchise, name: "Chainsaw Man", status: "confirmed", origin: "manual", category: "Anime and Manga", shopify_metaobject_id: "gid://shopify/Metaobject/970") }

      before { gone }

      it "says so, and offers to forget the link: the row then offers the entry again, and nothing is sent" do
        get admin_franchises_path

        expect(shop_cell(gone).text.squish).to start_with("Linked to an entry the shop no longer shows The reading of").and end_with("does not have it.")
        expect(entry_form(gone)).to be_nil
        form = row(gone).at_css("form[data-unlink-form]")
        expect(form["action"]).to eq(unlink_admin_franchise_path(gone))
        expect(form.at_css("input[type='submit']").to_h).to include("value" => "Forget the link", "class" => "btn btn-secondary btn-sm")
        expect(form.text.squish).to eq("If the entry was deleted in Shopify, forget the link: the row then says how “Chainsaw Man” gets an entry again. Nothing is sent to the shop.")

        post unlink_admin_franchise_path(gone)

        expect(flash[:notice]).to start_with("\"Chainsaw Man\" is no longer linked to an entry of the shop. Nothing was sent to the shop.")
        expect(gone.reload).to have_attributes(shopify_metaobject_id: nil, status: "confirmed", category: "Anime and Manga")
        expect(logged).to include([ :info, "franchise.entry_unlinked", { admin: admin.id, franchise: gone.id } ])
        expect(shop_requests).to be_empty
        expect(jobs).to be_empty

        get admin_franchises_path
        expect(shop_cell(gone).text.squish).to eq("No entry")
        expect(button_words(gone)).to eq("Create “Chainsaw Man” in #{ShopifyHelpers::SHOP}")
        expect(row(gone).at_css("form[data-unlink-form]")).to be_nil
      end

      it "creates nothing for it before the link is forgotten, and says what to press" do
        post entry_admin_franchise_path(gone), params: { shop: ShopifyHelpers::SHOP, name: "Chainsaw Man" }

        expect(flash[:alert]).to eq("\"Chainsaw Man\" is linked to an entry the shop no longer shows. If that entry was deleted in Shopify, press \"Forget the link\" in its row first.")
        expect(FranchisePush.count).to eq(0)
        expect(jobs).to be_empty
      end

      it "waits with forgetting for an attempt that is under way" do
        FranchisePush.create!(franchise: gone, franchise_name: gone.name, requested_by: admin.email, shop_domain: ShopifyHelpers::SHOP)

        post unlink_admin_franchise_path(gone)

        expect(flash[:alert]).to eq("The entry of \"Chainsaw Man\" is being created in the shop right now. Wait until its row shows what came of it, then try again.")
        expect(gone.reload.shopify_metaobject_id).to be_present
        get admin_franchises_path
        expect(row(gone).at_css("form[data-unlink-form]")).to be_nil
      end

      it "forgets no link to an entry the latest reading has, and none where the shop was never read" do
        elden = Franchise.find_by!(name: "Elden Ring")
        post unlink_admin_franchise_path(elden)
        expect(flash[:alert]).to eq("The latest reading of the shop has the entry of \"Elden Ring\": there is no link to forget.")
        expect(elden.reload.shopify_metaobject_id).to eq("gid://shopify/Metaobject/101")
        post unlink_admin_franchise_path(proposed)
        expect(flash[:alert]).to start_with("The latest reading of the shop has the entry")

        ShopReference.delete_all
        post unlink_admin_franchise_path(gone)
        expect(gone.reload.shopify_metaobject_id).to eq("gid://shopify/Metaobject/970")
        get admin_franchises_path
        expect(row(gone).at_css("form[data-unlink-form]")).to be_nil
      end
    end
  end
end
