require "rails_helper"

# The comparison of the shop's older products with the supplier's catalogue
# on the page "Shop inventory", and its vendors' page (#51, the revised
# plan's second pull request): what the page says of each product, what a
# person can choose, the one save of a page and the one save of the vendors.
# Nothing is written but a person's words, and nobody is asked. Every title
# is made up.
RSpec.describe "Admin shop inventory: the older products and the supplier's catalogue", type: :request do
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:now) { Time.utc(2026, 12, 24, 10) }
  let!(:supplier) { create(:fnc_supplier) }
  let(:walks) { catalogue_walks(supplier) }
  let(:kept) { stocked_product(skus: %w[made-up-kept], managed: true, listing: { supplier: supplier }) }
  let(:linked) { stocked_product(skus: %w[made-up-linked], listing: { supplier: supplier }) }
  let(:rows) do
    [
      inventory_row(1, title: "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-mira"),
      inventory_row(2, title: "Made-up Saga - Tavi | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-tavi"),
      inventory_row(3, title: "Made-up Saga - Orrin | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-orrin"),
      inventory_row(4, title: "Made-up Saga - Vale | by Other Works", vendor: "Other Works", handle: "made-up-vale"),
      inventory_row_of(kept.shop_variants.sole, title: "Made-up Saga - Kept | by Nimbus Studio", vendor: "Nimbus Studio"),
      inventory_row_of(linked.shop_variants.sole, title: "Made-up Saga - Linked | by Nimbus Studio", vendor: "Nimbus Studio")
    ]
  end

  around { |example| travel_to(now) { with_env(configured) { example.run } } }

  before do
    walks
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira", id: 101, walk: walks.last, kind: "pre_order", button: "add_to_cart", thumbnail_url: "https://cdn.example.com/made-up/mira.jpg")
    catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Tavi 2.0", id: 102, walk: walks.last, kind: "in_stock", button: "out_of_stock")
    catalogue_card("【PRE-ORDER】Nimbus Studio Tavi Deluxe", id: 103, walk: walks.first)
    store_inventory(rows, at: 7.days.ago)
    sign_in_admin(admin)
  end

  def html = Nokogiri::HTML5(response.body)
  def text(selector = "main") = html.at_css(selector)&.text&.squish
  def flash_text = html.at_css(".flash [role]")&.text&.squish
  def tabs = html.css("#list nav.tabs a").to_h { |tab| [ tab.text.squish[/\A(.*) \d+\z/, 1], tab.text.squish[/\d+\z/].to_i ] }
  def product(number) = html.at_css("#list tbody[data-product='#{number}']")
  def verdict(number) = product(number)&.at_css("[data-verdict]")
  def answer(number) = verdict(number)&.then { |found| [ found["data-verdict"], found["data-reason"] ] }
  def why(number) = verdict(number).at_css("[data-cell='why']").text.squish
  def choices(number) = html.css("input[type='radio'][name='choice[#{number}]']").to_h { |radio| [ radio["value"], radio.ancestors("label").first.text.squish ] }
  def seen(*numbers) = numbers.to_h { |number| [ number.to_s, html.at_css("input[type='hidden'][name='seen[#{number}]']")["value"] ] }
  def open_page(**query)
    get admin_shop_inventory_path(**query)
    expect(response).to have_http_status(:ok)
  end

  # Saves what a person chose under a tab: a product's number before its choice, as a Hash or written out.
  def decide(choice = {}, tab: "not_clear", seen: nil, **more)
    choice = choice.merge(more)
    open_page(tab: tab) unless seen
    post admin_shop_inventory_decisions_path, params: { tab: tab, choice: choice.transform_keys(&:to_s), seen: seen || self.seen(*choice.keys) }
  end

  # The cards beside product 2, as a decision keeps them.
  def beside = [ { "id" => "102", "title" => "【IN-STOCK】Nimbus Studio 1:6 Tavi 2.0" }, { "id" => "103", "title" => "【PRE-ORDER】Nimbus Studio Tavi Deluxe" } ]

  # Every table but a person's words, row by row.
  def everything_else
    ApplicationRecord.connection.tables.sort.without("vendor_decisions", "older_product_decisions", "schema_migrations", "ar_internal_metadata", "admin_sessions").to_h do |table|
      [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{ApplicationRecord.connection.quote_table_name(table)} ORDER BY 1").to_a ]
    end
  end

  describe "the panel" do
    it "says what the comparison rests on and how old that is, and numbers each class with a link to its tab" do
      open_page

      expect(html.css("main h1").map(&:text)).to eq([ "Shop inventory" ])
      expect(text("#comparison-basis")).to eq(
        "Compared with the supplier's catalogue as it was read completely 2026-12-21 15:00 UTC and again 2026-12-23 15:00 UTC, and with the shop as it was read 2026-12-17 10:00 UTC. " \
        "A reading of the catalogue counts for 30 days, so this comparison is good until 2027-01-20 15:00 UTC. After that, every product is “Not clear” until the catalogue has been read again, except those you left out and those of vendors that are not this supplier's."
      )
      links = html.css("#comparison-classes dt a").to_h { |link| [ link.text.squish, link["href"] ] }
      expect(links).to eq(
        "Still listed: 1" => "/admin/shop_inventory?tab=still_listed#list", "No longer listed: 1" => "/admin/shop_inventory?tab=no_longer_listed#list",
        "Not clear: 2" => "/admin/shop_inventory?tab=not_clear#list", "Left out: 0" => "/admin/shop_inventory?tab=left_out#list",
        "Not this supplier's: 0" => "/admin/shop_inventory?tab=not_suppliers#list"
      )
      expect(html.css("#comparison-classes dd").map { |meaning| meaning.text.squish }).to eq(Admin::OlderProductsHelper::CLASS_MEANS.values)
      expect(text("#comparison-known")).to eq("1 older product is linked to a listing by the import already. It is not compared here, because the app knows the listing: such a product's stock is taken over on its own page.")
      expect(text("#comparison-decisions")).to eq(Admin::OlderProductsHelper::DECISIONS_STAND)
      expect(html.at_css("#comparison a.btn")["href"]).to eq("/admin/shop_inventory/vendors")
      expect(html.css("#comparison form, #comparison button, #comparison input")).to be_empty
    end

    it "numbers the tabs as the panel does, and each tab lists exactly its products" do
      open_page

      expect(tabs).to include("Older products" => 5, "Still listed" => 1, "No longer listed" => 1, "Not clear" => 2, "Left out" => 0, "Not this supplier's" => 0, "Stock kept by the import" => 1)
      { "still_listed" => [ 1 ], "no_longer_listed" => [ 3 ], "not_clear" => [ 2, 4 ], "left_out" => [], "not_suppliers" => [] }.each do |tab, numbers|
        open_page(tab: tab)
        expect(html.css("#list tbody[data-product]").map { |body| body["data-product"].to_i }).to eq(numbers), tab
        expect(text("#list > p")).to start_with(Admin::OlderProductsHelper::CLASS_MEANS.fetch(tab)), tab
      end
    end

    it "says that a further reading of the catalogue is under way, and counts what it saw already" do
      catalogue_card("【PRE-ORDER】Nimbus Studio Orrin", id: 104, walk: create(:catalog_walk, supplier: supplier, started_at: 1.hour.ago))
      open_page(tab: "still_listed")

      expect(text("#comparison")).to include("A further reading of the catalogue is under way. Listings it has found so far count already; one it has not reached yet is not called missing.")
      expect(html.css("#list tbody[data-product]").map { |body| body["data-product"] }).to eq(%w[1 3])
    end

    it "says what is missing, and what to do, where the catalogue was not read completely twice" do
      walks.last.update_columns(status: "open", completed_at: nil)
      open_page(tab: "not_clear")

      expect(text("#comparison-basis")).to start_with(
        "Nothing is compared yet. Before the app can say that a product is still listed or no longer listed, the supplier's catalogue has to be read completely twice within 30 days: " \
        "a single reading can miss a listing. So far: 1 complete reading of the last 30 days (the latest 2026-12-21 15:00 UTC), and one under way. " \
        "What to do: a reading of the catalogue cannot be started from this page."
      )
      expect(text("#comparison-basis")).to end_with("Until two readings are complete, every older product stands under “Not clear”. You can already mark vendors and leave products out.")
      expect(html.at_css("#comparison-basis a")["href"]).to eq("/admin/sync_runs")
      expect(tabs).to include("Still listed" => 0, "No longer listed" => 0, "Not clear" => 4)
      expect(answer(3)).to eq(%w[not_clear no_basis])
      expect(why(3)).to eq("Not compared: the supplier's catalogue has not been read completely twice within the last 30 days.")
      expect(choices(3)).to eq("left_out" => "Leave it out: no later step touches it until I take that back", "" => "Not decided yet")
      expect(verdict(3).css("[data-card]")).to be_empty
    end

    it "does not call a further reading under way that is blocked" do
      create(:catalog_walk, :blocked, supplier: supplier, started_at: 1.hour.ago)
      open_page

      expect(text("#comparison")).to include("A further reading of the catalogue was started, but it is stopped: the supplier refused it, or it failed several times. " \
                                             "Whoever runs the application has to look at it on the page Supplier syncs. This comparison goes on without it.")
      expect(text("#comparison")).not_to include("under way")
    end

    it "names the complete readings that do not count, why, and what to do" do
      walks.last.update_columns(cards_not_kept: 2)
      open_page
      expect(text("#comparison-basis")).to include(
        "So far: 1 complete reading of the last 30 days (the latest 2026-12-21 15:00 UTC). 1 complete reading does not count (the latest 2026-12-23 15:00 UTC): the catalogue showed 2 listings the app could not read, " \
        "and that may be just the one it would then call missing. Whoever runs the application has to find out why before the next reading is started, or that one will not count either."
      )

      walks.first.update_columns(stated_total: nil)
      open_page
      expect(text("#comparison-basis")).to include("So far: no complete reading of the last 30 days that counts. 1 complete reading does not count (the latest 2026-12-23 15:00 UTC): the catalogue showed 2 listings")
      expect(text("#comparison-basis")).to include("1 complete reading does not count (the latest 2026-12-21 15:00 UTC): the catalogue did not say how many listings it has, so nobody can tell whether the reading reached all of them. A further reading is needed.")
    end

    it "says so where no walk is complete, where one is blocked, and where the two began at different addresses" do
      CatalogWalk.where(id: walks.first.id).update_all(status: "stopped", completed_at: nil, stopped_at: now, stopped_by: "spec")
      CatalogWalk.where(id: walks.last.id).update_all(status: "blocked", completed_at: nil, blocked_at: now)
      open_page
      expect(text("#comparison-basis")).to include("So far: no complete reading of the last 30 days, and one that is blocked and waits for a person.")

      CatalogWalk.update_all(status: "complete", completed_at: now - 1.hour, blocked_at: nil, stopped_at: nil, stopped_by: nil)
      CatalogWalk.where(id: walks.first.id).update_all(start_url: "#{supplier.base_url}/another/")
      open_page
      expect(text("#comparison-basis")).to include("So far: 2 complete readings of the last 30 days (the latest 2026-12-24 09:00 UTC). They began at different addresses of the catalogue, so they cannot be used together.")
    end

    it "compares with nothing where there is not exactly one active supplier" do
      create(:supplier)
      open_page

      expect(text("#comparison-basis")).to eq("Nothing is compared: there is not exactly one active supplier, so there is no catalogue to compare the shop with.")
      expect(tabs).to include("Still listed" => 0, "No longer listed" => 0, "Not clear" => 4)
    end

    it "is not shown before the shop was read" do
      ShopInventoryReading.update_all(state: "replaced")
      open_page

      expect(html.at_css("#comparison")).to be_nil
    end
  end

  describe "a product in the list" do
    it "carries its class and the reason under every tab, with a link to where it is decided, and choices only under the comparison's tabs" do
      open_page

      expect([ answer(1), answer(2), answer(3), answer(4) ]).to eq([ %w[still_listed one_card], %w[not_clear near_cards], %w[no_longer_listed no_card], %w[not_clear studio_unknown] ])
      expect([ verdict(kept.shop_product.number), verdict(linked.shop_product.number) ]).to eq([ nil, nil ])
      expect(verdict(2).at_css("a").then { |link| [ link.text, link["href"] ] }).to eq([ "Decide on this product", "/admin/shop_inventory?q=made-up-tavi&tab=not_clear#list" ])
      expect(verdict(1).at_css("a").then { |link| [ link.text, link["href"] ] }).to eq([ "Show this product under “Still listed”", "/admin/shop_inventory?q=made-up-mira&tab=still_listed#list" ])
      expect(html.css("form#decisions, #save-decisions, input[type='radio'], input[name^='seen'], [data-card]")).to be_empty

      get verdict(2).at_css("a")["href"]
      expect(html.css("#list tbody[data-product]").map { |body| body["data-product"] }).to eq(%w[2])
      expect(choices(2).keys).to eq([ "card:102", "card:103", "none", "left_out", "" ])
      expect(choices(2)["none"]).to eq("It is none of these: the supplier no longer lists it")
    end

    it "says in a sentence why it has its class, and what to do" do
      open_page

      expect(why(1)).to eq("The supplier's catalogue shows exactly one listing of this studio with exactly this name. It can be taken in for its stock.")
      expect(why(2)).to eq("The catalogue has a listing of this studio that shares part of this product's title, but the two titles do not say the same: it may be this figure, or another version, edition or scale of it. " \
                           "Open the listing, compare, and choose.")
      expect(why(3)).to eq("The supplier's catalogue shows listings of this studio, but in two complete readings none of them has a word of the figure's name. If you know the supplier still lists it, leave it out.")
      expect(why(4)).to eq("The catalogue has never shown a listing under the studio name “Other Works”. Either the supplier removed everything of this studio, or it writes the name differently. " \
                           "If you know that the supplier no longer lists this figure, say so. If you are not sure, leave it undecided.")
    end

    # [ the reason, the card (nil: Mira's, last seen by the older walk), the shop's title, what the sentence begins with, what it says to do ]
    [
      [ "card_missed", nil, "Made-up Saga - Mira | by Nimbus Studio", "One listing fits this title, but it may have been taken down", "If it is there, choose it; if it is gone, say that the supplier no longer lists it; or wait" ],
      [ "name_alike", "Nimbus Studio 1:6 Mirra", "Made-up Saga - Mira | by Nimbus Studio", "The catalogue has a listing of this studio whose name is written almost like this product's", "compare, and choose." ],
      [ "studio_alike", "Nimbvs Studio 1:6 Mira", "Made-up Saga - Mira | by Nimbus Studio", "The catalogue has a listing that shares part of this product's title, and its studio is written almost like “Nimbus Studio”", "compare, and choose." ],
      [ "title_order", "Nimbus Studio 1:6 Mira", "Mira - Hollow Kingdoms | by Nimbus Studio", "A listing of this studio names “Mira”, which this title has at the beginning, where the franchise belongs.", "compare, and choose." ],
      [ "franchise_card", "Nimbus Studio 1:6 Saga", "Made-up Saga - Mira | by Nimbus Studio", "The catalogue has a listing of this studio that names the series (“Made-up Saga”) and no figure.",
        "If it is, choose the listing, or leave this product out if another figure of the series has the listing already: a listing belongs to one product only. If it is not, say" ],
      [ "unnamed_card", "Nimbus Studio 1:6 米拉", "Made-up Saga - Mira | by Nimbus Studio", "The catalogue has a listing whose title does not say in Latin letters which figure it shows", "look at its picture, and choose." ]
    ].each do |reason, card, title, says, asks|
      it "explains #{reason.tr('_', ' ')}, offers the listing, and saves the choice" do
        one = CatalogCard.find_by(external_id: "101")
        card ? one.update!(title: card) : one.update!(last_seen_at: walks.first.completed_at)
        ShopInventoryReading.current.update_columns(state: "replaced")
        store_inventory([ inventory_row(1, title: title, vendor: "Nimbus Studio", handle: "made-up-mira") ], at: now)

        open_page(tab: "not_clear")
        expect(answer(1)).to eq([ "not_clear", reason ])
        expect(why(1)).to start_with(says).and include(asks)
        expect(choices(1)).to eq("card:101" => "It is this listing", "none" => "It is not this listing: the supplier no longer lists it",
                                 "left_out" => "Leave it out: no later step touches it until I take that back", "" => "Not decided yet")
        expect(html.css("#filters select[name='why'] option").map(&:text)).to eq([ "All", "#{Admin::InventoryList::WHY_WORDS.fetch(reason)} (1)" ])

        decide(1 => "card:101")
        open_page
        expect(answer(1)).to eq(%w[still_listed decided])
      end
    end

    it "has a short name and a sentence for every reason the classes give" do
      source = Rails.root.join("app/services/older_products/classes.rb").read
      given = source.scan(/build\(product, "not_clear", :(\w+)/).flatten + source.scan(/return :(\w+) (?:if|unless)/).flatten + source.scan(/^\s+:(\w+) if/).flatten +
              OlderProducts::Classes::DOUBTS.map(&:to_s) + %w[title_form studio_differs]

      expect(given.uniq.sort).to eq(Admin::InventoryList::WHY_WORDS.keys.sort)
    end

    it "shows the listings beside a product that is not clear: the supplier's title, address and picture, what the card says, and when it was last seen" do
      open_page(tab: "not_clear")
      shown = verdict(2).css("[data-card]")

      expect(shown.map { |card| card["data-card"] }).to eq(%w[102 103])
      expect(shown.first.at_css("a").then { |link| [ link.text.squish, link["href"], link["rel"] ] }).to eq([ "【IN-STOCK】Nimbus Studio 1:6 Tavi 2.0", "#{supplier.base_url}/card-102/", "noopener noreferrer" ])
      expect(shown.first.text.squish).to include("in stock, sold out last seen on the catalogue 2026-12-23 15:00 UTC")
      expect(shown.last.text.squish).to include("last seen on the catalogue 2026-12-21 15:00 UTC")
      expect(verdict(2).text).not_to include("fits the whole title")
      expect(verdict(4).css("[data-card]")).to be_empty
      expect(verdict(4).text.squish).to include("The catalogue shows no listing of this studio that has a word of the figure's name.")
      expect(choices(4)).to eq("none" => "The supplier no longer lists it", "left_out" => "Leave it out: no later step touches it until I take that back", "" => "Not decided yet")
    end

    it "shows the one listing of a product that is still listed, at the supplier's address, and marks it as fitting" do
      open_page(tab: "still_listed")
      card = verdict(1).css("[data-card]").sole

      expect(card.at_css("img")["src"]).to eq("https://cdn.example.com/made-up/mira.jpg")
      expect(card.css(".badge").map { |badge| badge.text.squish }).to eq([ "fits the whole title" ])
      expect(card.text.squish).to end_with("fits the whole title pre-order, can be bought last seen on the catalogue 2026-12-23 15:00 UTC")
      expect(card.css("input")).to be_empty
      expect(choices(1)).to eq("left_out" => "Leave it out: no later step touches it until I take that back", "" => "Keep it as it is")
    end

    it "preselects nothing but “not decided”, and binds every choice to the page's one form" do
      open_page(tab: "not_clear")

      expect(html.css("form#decisions").size).to eq(1)
      expect(html.at_css("form#decisions").then { |form| [ form["action"], form["method"] ] }).to eq([ "/admin/shop_inventory/decisions", "post" ])
      expect(html.css("form#decisions input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }.except("authenticity_token")).to eq("tab" => "not_clear", "page" => "1")
      expect(html.css("input[type='radio'][checked]").map { |radio| [ radio["name"], radio["value"] ] }).to eq([ [ "choice[2]", "" ], [ "choice[4]", "" ] ])
      expect(html.css("#list input[type='radio'], #list input[name^='seen']").map { |field| field["form"] }.uniq).to eq([ "decisions" ])
      expect(html.css("#list fieldset legend").map { |legend| legend.text.squish }).to eq([ "Your decision for Made-up Saga - Tavi | by Nimbus Studio", "Your decision for Made-up Saga - Vale | by Other Works" ])
      expect(html.at_css("#save-decisions button").then { |button| [ button.text, button["form"], button["type"] ] }).to eq([ "Save the decisions on this page", "decisions", "submit" ])
      expect(text("#save-decisions p")).to eq("Only the rows you chose something for are saved, with your name and the time. Nothing is written to the shop. " \
                                             "Save before you go to another page of the list: a choice that is not saved is lost.")
      expect(seen(2, 4).values).to all(match(/\A\h{24}\z/))
    end

    it "offers the filter by the reason, with the number of each, and keeps it in the form's address" do
      open_page(tab: "not_clear")
      expect(html.css("#filters select[name='why'] option").map { |option| [ option["value"], option.text ] }).to eq(
        [ [ "", "All" ], [ "near_cards", "A listing shares part of the title (1)" ], [ "studio_unknown", "Studio not on the catalogue (1)" ] ]
      )

      open_page(tab: "not_clear", why: "studio_unknown")
      expect(html.css("#list tbody[data-product]").map { |body| body["data-product"] }).to eq(%w[4])
      expect(tabs).to include("Not clear" => 1, "Still listed" => 0)
      expect(text("#list .chip")).to include("Why not clear: Studio not on the catalogue")
      expect(html.css("form#decisions input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }).to include("why" => "studio_unknown", "tab" => "not_clear")

      open_page(why: "anything")
      expect(html.at_css("#filters select[name='why']")).to be_nil
    end
  end

  describe "saving the decisions of a page" do
    it "writes a row per choice with who and when, changes nothing else, asks nobody, and returns to the list where it was" do
      open_page(tab: "not_clear", why: "near_cards")
      before = everything_else

      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", why: "near_cards", page: "1", choice: { "2" => "card:103" }, seen: seen(2) }

      expect(response).to redirect_to("/admin/shop_inventory?page=1&tab=not_clear&why=near_cards#list")
      expect(OlderProductDecision.sole).to have_attributes(
        shopify_product_id: "gid://shopify/Product/2", kind: "card", card_external_id: "103", card_title: "【PRE-ORDER】Nimbus Studio Tavi Deluxe", supplier_id: supplier.id,
        product_title: "Made-up Saga - Tavi | by Nimbus Studio", vendor: "Nimbus Studio", candidates: beside, decided_by: "anna@example.com", created_at: now
      )
      expect(everything_else).to eq(before)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
      expect(enqueued_jobs).to be_empty
      follow_redirect!
      expect(flash_text).to eq("1 decision saved.")

      open_page(tab: "still_listed")
      expect(answer(2)).to eq(%w[still_listed decided])
      expect(why(2)).to eq("A decision of anna@example.com, 2026-12-24 10:00 UTC: it is the listing “【PRE-ORDER】Nimbus Studio Tavi Deluxe”. It can be taken in for its stock.")
      expect(verdict(2).css("[data-card]").map { |card| card["data-card"] }).to eq(%w[103])
      expect(choices(2)).to eq("left_out" => "Leave it out: no later step touches it until I take that back", "take_back" => "Take the decision back: let the app compare again", "" => "Keep it as it is")
    end

    it "takes every kind of choice of one page in one save" do
      decide(2 => "none", 4 => "left_out")
      follow_redirect!

      expect(flash_text).to eq("2 decisions saved.")
      expect(OlderProductDecision.order(:id).pluck(:shopify_product_id, :kind, :candidates)).to eq([ [ "gid://shopify/Product/2", "none", beside ], [ "gid://shopify/Product/4", "left_out", [] ] ])
      expect(tabs).to include("Not clear" => 0, "No longer listed" => 2, "Left out" => 1)

      open_page(tab: "no_longer_listed")
      expect(why(2)).to eq("A decision of anna@example.com, 2026-12-24 10:00 UTC: the supplier no longer lists it. If that was a mistake, take it back.")
      expect(choices(3)).to eq("left_out" => "Leave it out: no later step touches it until I take that back", "" => "Keep it as it is")
      open_page(tab: "left_out")
      expect(why(4)).to eq("Left out (anna@example.com, 2026-12-24 10:00 UTC). No later step touches this product, whatever the catalogue shows, until you take that back.")
      expect(choices(4)).to eq("take_back" => "Take it back: compare this product again", "" => "Keep it as it is")
    end

    it "takes a word back" do
      decide(4 => "left_out")
      decide({ 4 => "take_back" }, tab: "left_out")
      follow_redirect!

      expect(flash_text).to eq("1 decision saved.")
      expect(OlderProductDecision.order(:id).pluck(:kind, :decided_by)).to eq([ [ "left_out", "anna@example.com" ], [ "taken_back", "anna@example.com" ] ])
      expect(tabs).to include("Left out" => 0, "Not clear" => 2)
    end

    it "saves nothing where nothing was chosen, and says so" do
      open_page(tab: "not_clear")
      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "2" => "", "4" => "" }, seen: seen(2, 4) }
      follow_redirect!

      expect(flash_text).to eq(Admin::InventoryDecisionsController::NOTHING)
      expect(OlderProductDecision.count).to eq(0)
    end

    it "leaves a product alone that is no longer what the page showed, saves the others, and says how many" do
      open_page(tab: "not_clear")
      shown = seen(2, 4)
      catalogue_card("【PRE-ORDER】Nimbus Studio Tavi Beach", id: 105, walk: walks.last)

      decide({ 2 => "none", 4 => "left_out" }, seen: shown)
      follow_redirect!

      expect(flash_text).to eq("1 decision saved. 1 product was not saved: what the page showed of it had changed by the time you saved " \
                               "(the shop or the catalogue was read again, or somebody else decided). Look at it again and choose once more.")
      expect(OlderProductDecision.pluck(:shopify_product_id, :kind)).to eq([ [ "gid://shopify/Product/4", "left_out" ] ])
    end

    it "saves neither of two products one listing was chosen for, says so on both rows, and saves the others" do
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory(rows + [ inventory_row(5, title: "Made-up Saga - Tavi | Night | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-tavi-night") ], at: 7.days.ago)
      decide({ 2 => "card:103", 5 => "card:103", 4 => "left_out" })
      follow_redirect!

      expect(flash_text).to eq("1 decision saved. 2 products were not saved, because you chose one listing for more than one of them: “Made-up Saga - Tavi | by Nimbus Studio” and " \
                               "“Made-up Saga - Tavi | Night | by Nimbus Studio”. A listing belongs to one product only. Choose it for the right one.")
      expect(OlderProductDecision.pluck(:shopify_product_id, :kind)).to eq([ [ "gid://shopify/Product/4", "left_out" ] ])
      note = "Not saved: you chose the same listing for this product and for another one. A listing belongs to one product only. Choose it for the right one, and something else for the other."
      expect([ 2, 5 ].map { |number| verdict(number).at_css("[data-cell='twice']")&.text&.squish }).to eq([ note, note ])
      expect(choices(2)).to include("card:103" => "It is this listing")

      open_page(tab: "not_clear")
      expect(html.css("[data-cell='twice']")).to be_empty
    end

    it "names four products at most in the answer" do
      many = (11..16).map { |number| inventory_row(number, title: "Made-up Saga - Tavi | No #{number} | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-#{number}") }
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory(many, at: 7.days.ago)
      decide((11..16).to_h { |number| [ number, "card:103" ] })
      follow_redirect!

      expect(flash_text).to start_with("0 decisions saved. 6 products were not saved,").and include("No 14 | by Nimbus Studio”, and 2 more. A listing")
      expect(html.css("[data-cell='twice']").size).to eq(6)
    end

    it "refuses a choice the product's class does not offer, and anything that is not a choice" do
      open_page
      post admin_shop_inventory_decisions_path, params: { choice: { "1" => "none", "2" => "card:101", "3" => "card:101", "4" => "still_listed", "x" => "left_out", "5" => [ "left_out" ] },
                                                          seen: { "1" => Admin::InventoryList.new({}).comparison["gid://shopify/Product/1"].signature,
                                                                  "2" => Admin::InventoryList.new({}).comparison["gid://shopify/Product/2"].signature,
                                                                  "3" => Admin::InventoryList.new({}).comparison["gid://shopify/Product/3"].signature,
                                                                  "4" => Admin::InventoryList.new({}).comparison["gid://shopify/Product/4"].signature } }
      follow_redirect!

      expect(OlderProductDecision.count).to eq(0)
      expect(flash_text).to start_with("0 decisions saved. 4 products were not saved: what the page showed of them had changed")

      post admin_shop_inventory_decisions_path, params: { choice: "left_out", seen: "x", tab: [ "not_clear" ], page: { "a" => "b" } }
      expect(response).to redirect_to("/admin/shop_inventory#list")
      expect(OlderProductDecision.count).to eq(0)
    end

    it "decides nothing about a product the import keeps or knows" do
      number = kept.shop_product.number
      post admin_shop_inventory_decisions_path, params: { choice: { number => "left_out", linked.shop_product.number => "left_out" }, seen: { number => "0" * 24, linked.shop_product.number => "0" * 24 } }

      expect(OlderProductDecision.count).to eq(0)
    end

    it "logs who saved and how many, and no title, vendor or address" do
      open_page(tab: "not_clear")
      events = []
      allow(EventLog).to receive(:info) { |name, **payload| events << [ name, payload ] }

      post admin_shop_inventory_decisions_path, params: { tab: "not_clear", choice: { "2" => "none", "4" => "card:101" }, seen: seen(2, 4) }

      expect(events.select { |name, _| name.start_with?("inventory.") }).to eq([ [ "inventory.products_decided", { admin: admin.id, saved: 1, changed: 0, refused: 1, twice: 0 } ] ])
    end
  end

  describe "a listing that belongs to another product" do
    let(:tavis) { rows + [ inventory_row(5, title: "Made-up Saga - Tavi | Night | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-tavi-night") ] }

    before do
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory(tavis, at: 7.days.ago)
    end

    it "cannot be chosen: its place says for which product it was chosen, and that that decision is taken back first" do
      decide(2 => "card:103")
      open_page(tab: "not_clear")

      expect(choices(5).keys).to eq([ "card:102", "none", "left_out", "" ])
      place = verdict(5).at_css("[data-card='103'] [data-cell='owner']")
      expect(place.text.squish).to eq("This listing was chosen for “Made-up Saga - Tavi | by Nimbus Studio”. If it is the listing of the product here, open that product and take its decision back first.")
      get place.at_css("a")["href"]
      expect(html.css("#list tbody[data-product]").map { |body| body["data-product"] }).to eq(%w[2])

      decide({ 2 => "take_back" }, tab: "still_listed")
      open_page(tab: "not_clear")
      expect(choices(5).keys).to include("card:103")
    end

    it "says the same where it is the one that fits, and what the import linked" do
      catalogue_card("【PRE-ORDER】Nimbus Studio Vale Orrin", id: 107, walk: walks.last)
      linked.sources.first.product.update!(external_id: "101")
      open_page(tab: "not_clear")

      expect(answer(1)).to eq(%w[not_clear card_taken])
      expect(why(1)).to eq("The listing that fits this title already belongs to “Made-up Saga - Linked | by Nimbus Studio”: the import linked it. If this is a second product of the same figure, leave it out.")
      expect(verdict(1).at_css("[data-cell='owner']").text.squish).to eq("The import has linked this listing to “Made-up Saga - Linked | by Nimbus Studio”, so it cannot be chosen here.")
      expect(choices(1).keys).to eq([ "none", "left_out", "" ])
    end

    it "is named where a decision ends for it" do
      decide(2 => "card:103")
      linked.sources.first.product.update!(external_id: "103")
      open_page(tab: "not_clear")
      expect(answer(2)).to eq(%w[not_clear card_taken])
      expect(why(2)).to end_with("The import has linked that listing to “Made-up Saga - Linked | by Nimbus Studio” since, so the decision no longer counts. Choose something else, or leave this product out.")

      linked.sources.first.product.update!(external_id: "9999")
      row = OlderProductDecision.sole
      OlderProductDecision.create!(row.attributes.except("id").merge("shopify_product_id" => "gid://shopify/Product/5", "product_title" => "Made-up Saga - Tavi | Night | by Nimbus Studio"))
      open_page(tab: "not_clear")
      expect(why(2)).to end_with("That listing was chosen for “Made-up Saga - Tavi | Night | by Nimbus Studio” as well, and a listing belongs to one product only, so neither decision counts. Take back the one that is wrong.")
      expect(choices(2).keys).to eq([ "card:102", "none", "left_out", "take_back", "" ])
    end
  end

  it "names the similar listings beside the one that fits, folded and with no choice, and none where there is none" do
    open_page(tab: "still_listed")
    expect(verdict(1).at_css("[data-cell='beside']")).to be_nil

    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", id: 108, walk: walks.last, kind: "pre_order", button: "out_of_stock")
    open_page(tab: "still_listed")
    expect(answer(1)).to eq(%w[still_listed one_card])
    expect(verdict(1).css("[data-card]").map { |card| card["data-card"] }).to eq(%w[101])
    beside = verdict(1).at_css("details[data-cell='beside']")
    expect([ beside["open"], beside.at_css("summary").text ]).to eq([ nil, "1 other listing of this studio shares part of the title" ])
    expect(beside.css("li").map { |item| [ item.at_css("a")["href"], item.text.squish ] }).to eq([ [ "#{supplier.base_url}/card-108/", "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0 pre-order, sold out" ] ])
    expect(beside.css("input")).to be_empty

    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira & Tavi", id: 109, walk: walks.last)
    open_page(tab: "still_listed")
    expect(text("[data-verdict] summary")).to eq("2 other listings of this studio share part of the title")
    open_page
    expect(html.css("[data-cell='beside']")).to be_empty
  end

  it "says that the in-stock listing counts before the pre-order of the same figure, and names the pre-order beside it" do
    catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Mira", id: 110, walk: walks.last, kind: "in_stock", button: "out_of_stock")
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", id: 108, walk: walks.last, kind: "pre_order", button: "out_of_stock")
    open_page(tab: "still_listed")

    expect(answer(1)).to eq(%w[still_listed in_stock_first])
    expect(why(1)).to eq("The supplier's catalogue shows two listings of this studio with exactly this name: an in-stock listing and a pre-order. The in-stock listing counts, even while it is sold out. It can be taken in for its stock.")
    expect(verdict(1).css("[data-card]").map { |card| card["data-card"] }).to eq(%w[110])
    named = verdict(1).at_css("[data-cell='pre-order']")
    expect([ named.text.squish, named.at_css("a")["href"] ]).to eq([ "Pre-order of the same figure: 【PRE-ORDER】Nimbus Studio 1:6 Mira pre-order, can be bought", "#{supplier.base_url}/card-101/" ])
    expect(verdict(1).css("[data-beside]").map { |card| card["data-beside"] }).to eq(%w[108])
    expect(choices(1).keys).to eq([ "left_out", "" ])
    CatalogCard.where(external_id: "110").delete_all
    open_page(tab: "still_listed")
    expect([ answer(1), verdict(1).at_css("[data-cell='pre-order']") ]).to eq([ %w[still_listed one_card], nil ])
  end

  it "says why a product stays not clear although an in-stock listing and a pre-order fit it, and offers both" do
    in_stock = catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Mira", id: 110, walk: walks.first, kind: "in_stock", button: "out_of_stock")
    explained = lambda do |reason|
      open_page(tab: "not_clear")
      expect(answer(1)).to eq([ "not_clear", reason ])
      expect(verdict(1).css("[data-card]").map { |card| card["data-card"] }).to include("101", "110")
      why(1)
    end
    expect(explained["card_missed"]).to start_with("An in-stock listing and a pre-order fit this title. The in-stock listing would count, but it may have been taken down").and include("if it is gone, choose the pre-order; or wait")

    in_stock.update!(last_seen_at: walks.last.completed_at)
    version = catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Mira A version", id: 111, walk: walks.last, kind: "in_stock", button: "add_to_cart")
    expect(explained["near_cards"]).to start_with("An in-stock listing and a pre-order fit this title. The in-stock listing would count, but the catalogue does not say that it can still be bought").and include("Open the listings, compare, and choose.")

    version.delete
    linked.sources.first.product.update!(external_id: "101")
    expect(explained["card_taken"]).to eq("One of the two listings that fit this title already belongs to “Made-up Saga - Linked | by Nimbus Studio”: the import linked it. If this is a second product of the same figure, leave it out.")
    expect(choices(1).keys).to eq([ "card:110", "none", "left_out", "" ])

    linked.sources.first.product.update!(external_id: "9999")
    ShopInventoryReading.current.update_columns(state: "replaced")
    store_inventory(rows + [ inventory_row(5, title: "Made-up Saga - Mira | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-mira-again") ], at: now)
    expect(explained["card_for_several"]).to start_with("An in-stock listing and a pre-order fit this title, and at least one of them also fits another product of the shop (“Made-up Saga - Mira | by Nimbus Studio”). A listing belongs")
  end

  it "says why a product stays not clear whose fitting listing is sold out while another version can be bought" do
    CatalogCard.find_by!(external_id: "101").update!(button: "out_of_stock")
    catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Mira A version", id: 108, walk: walks.last, kind: "in_stock", button: "add_to_cart")

    open_page(tab: "not_clear")
    expect(answer(1)).to eq(%w[not_clear near_cards])
    expect(why(1)).to include("One listing fits this title, but the catalogue does not say that it can still be bought", "Open both listings, compare, and choose.")
    expect(verdict(1).css("[data-card]").map { |card| [ card["data-card"], card.text.include?("fits the whole title") ] }).to eq([ [ "101", true ], [ "108", false ] ])
    expect(choices(1).keys).to include("card:101", "card:108", "none")
    expect(why(2)).to include("shares part of this product's title")
  end

  it "says of a product whose vendor is not the studio its title names as which of the two it was compared, and what to do" do
    says = "The vendor (“Our Own Shop”) and the studio the title names (“Nimbus Studio”) are not the same."
    compared = "#{says} The catalogue has shown listings of “Nimbus Studio” only, so the app compared the product with those."
    ShopInventoryReading.current.update_columns(state: "replaced")
    titles = [ "Mira | by Nimbus Studio", "Tavi | by Nimbus Studio", "Orrin | by Nimbus Studio", "Mira | by Vale" ].map { |rest| "Made-up Saga - #{rest}" }
    store_inventory(titles.each_with_index.map { |title, index| inventory_row(index + 1, title: title, vendor: "Our Own Shop", handle: "made-up-#{index}") }, at: 7.days.ago)
    open_page

    expect([ answer(1), answer(2), answer(3), answer(4) ]).to eq([ %w[still_listed one_card], %w[not_clear near_cards], %w[not_clear studio_differs], %w[not_clear studio_differs] ])
    expect(why(1)).to eq("#{compared} The supplier's catalogue shows exactly one listing of this studio with exactly this name. It can be taken in for its stock.")
    expect(why(2)).to start_with("#{compared} The catalogue has a listing of this studio that shares part of this product's title")
    expect(why(3)).to eq("#{compared} None of them has a word of the figure's name. Because the vendor and the studio differ, the app does not say by itself that the supplier no longer lists it. " \
                         "Please decide yourself, or correct the vendor or the title in Shopify and read the shop's inventory again.")
    expect(why(4)).to eq("The vendor (“Our Own Shop”) and the studio the title names (“Vale”) are not the same, so the app cannot tell whose listings to compare it with. " \
                         "Please decide yourself, or correct the vendor or the title in Shopify and read the shop's inventory again.")
  end

  it "says of a listing only its page speaks for when that could be opened" do
    create(:product, supplier: supplier, external_id: "109", original_title: "【IN-STOCK】Nimbus Studio 1:6 Orrin", source_url: "https://supplier.example/orrin/", first_seen_at: 60.days.ago, last_seen_at: 40.days.ago, last_scraped_at: 1.day.ago)
    open_page(tab: "not_clear")

    expect(answer(3)).to eq(%w[not_clear card_missed])
    expect(verdict(3).at_css("[data-card]").text.squish).to include("last seen on the catalogue 2026-11-14 10:00 UTC its page could still be opened 2026-12-23 10:00 UTC")
    expect(verdict(2).text).not_to include("could still be opened")
  end

  describe "listings whose studio the app cannot read" do
    it "are counted and named on the panel, and pointed to under “No longer listed”" do
      open_page(tab: "no_longer_listed")
      expect(html.at_css("#comparison-unreadable")).to be_nil

      catalogue_card("【预定】米拉", id: 110, walk: walks.last)
      open_page(tab: "no_longer_listed")
      expect(answer(3)).to eq(%w[no_longer_listed no_card])
      expect(text("#comparison-unreadable")).to eq(
        "1 listing of the catalogue the app cannot read. The title begins in other letters than ours, so the app does not know the studio, and compares it with no product. " \
        "A product under “No longer listed” may be one of these. Open the listing and look at the picture. If you find one of your products, leave that product out. 【预定】米拉"
      )
      expect(html.at_css("#comparison-unreadable a")["href"]).to eq("#{supplier.base_url}/card-110/")
      expect(text("#list > p")).to end_with("1 listing the app cannot read may be among them too.")
      expect(html.at_css("#list > p a")["href"]).to eq("#comparison-unreadable")
      open_page(tab: "still_listed")
      expect(text("#list > p")).not_to include("cannot read")
    end

    it "are named up to twenty" do
      21.times { |index| catalogue_card("【预定】米拉", id: 200 + index, walk: walks.last) }
      open_page

      expect(html.css("#comparison-unreadable li").size).to eq(20)
      expect(text("#comparison-unreadable")).to end_with("These are the first 20 of 21.")
    end
  end

  describe "a decision whose basis changed" do
    it "returns the product to “Not clear” with what happened, keeps the decision on the page, and lets a person choose again or take it back" do
      decide(2 => "card:103")
      CatalogCard.where(external_id: "103").update_all(last_seen_at: walks.first.started_at - 1.day)

      open_page(tab: "not_clear")
      expect(answer(2)).to eq(%w[not_clear card_gone])
      expect(why(2)).to eq("A decision of anna@example.com, 2026-12-24 10:00 UTC: it is the listing “【PRE-ORDER】Nimbus Studio Tavi Deluxe”. " \
                           "The supplier's catalogue no longer shows that listing, so the decision no longer counts. Choose again: another listing, or that the supplier no longer lists it.")
      expect(choices(2).keys).to eq([ "card:102", "none", "left_out", "take_back", "" ])
      expect(html.css("#filters select[name='why'] option").map(&:text)).to include("Decided, then the listing went (1)")
      expect(OlderProductDecision.count).to eq(1)
    end

    it "says that the title was changed in the shop, with the title the decision was made for" do
      decide(2 => "none")
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory(rows.dup.tap { |changed| changed[1] = inventory_row(2, title: "Made-up Saga - Tavi 2.0 | by Nimbus Studio", vendor: "Nimbus Studio", handle: "made-up-tavi") }, at: now)

      open_page(tab: "not_clear")
      expect(answer(2)).to eq(%w[not_clear title_changed])
      expect(why(2)).to eq("A decision of anna@example.com, 2026-12-24 10:00 UTC: the supplier no longer lists it. It was made for the title “Made-up Saga - Tavi | by Nimbus Studio”. " \
                           "The title or the vendor has been changed in the shop since, so the decision no longer counts. Choose again.")
    end

    it "marks the listing that was not there when the person decided" do
      decide(2 => "none")
      catalogue_card("【IN-STOCK】Nimbus Studio 1:6 Tavi", id: 106, walk: walks.last)

      open_page(tab: "not_clear")
      expect(answer(2)).to eq(%w[not_clear new_card])
      expect(why(2)).to end_with("Since then the catalogue shows a similar listing that was not there when it was made, or that had another title (marked “new”), so the decision no longer counts. Choose again.")
      expect(verdict(2).css("[data-card]").to_h { |card| [ card["data-card"], card.css(".badge").map { |badge| badge.text.squish } ] }).to eq(
        "106" => [ "fits the whole title", "new" ], "102" => [], "103" => []
      )
    end

    it "says that the supplier gave the chosen listing another title" do
      decide(2 => "card:103")
      CatalogCard.find_by(external_id: "103").update!(title: "【PRE-ORDER】Nimbus Studio Tavi & Vale")

      open_page(tab: "not_clear")
      expect(answer(2)).to eq(%w[not_clear card_renamed])
      expect(why(2)).to end_with("it is the listing “【PRE-ORDER】Nimbus Studio Tavi Deluxe”. The supplier has given that listing another title since, so it may show another figure now " \
                                 "and the decision no longer counts. Open the listing, then choose again.")
    end

    it "keeps a decision while the catalogue is not read twice, and says that it counts again afterwards" do
      decide(2 => "none")
      walks.last.update_columns(cards_not_kept: 1)

      open_page(tab: "not_clear")
      expect(why(2)).to eq("Not compared: the supplier's catalogue has not been read completely twice within the last 30 days. " \
                           "A decision of anna@example.com, 2026-12-24 10:00 UTC: the supplier no longer lists it. It is kept, and counts again once the catalogue has been read.")
      expect(choices(2)).to eq("left_out" => "Leave it out: no later step touches it until I take that back", "take_back" => "Take the decision back: let the app compare again", "" => "Keep it as it is")
      expect(choices(2).keys).to eq([ "left_out", "take_back", "" ])
    end
  end

  describe "the vendors' page" do
    def vendors = html.css("#vendors tbody tr").to_h { |row| [ row["data-vendor"], row.css("td").to_h { |cell| [ cell["data-cell"], cell.text.squish ] } ] }
    def ticks = html.css("#vendors tbody tr").to_h { |row| [ row["data-vendor"], row.at_css("input[type='checkbox']")["checked"].present? ] }
    def open_vendors
      get admin_shop_inventory_vendors_path
      expect(response).to have_http_status(:ok)
    end

    # The form's fields as a browser sends them, from the page as it is now.
    def fields
      open_vendors
      html.css("#vendors tbody tr").map { |row| row.css("input[type='hidden']").to_h { |field| [ field["name"][/\[(\w+)\]\z/, 1], field["value"].to_s ] } }
    end

    # Ticks exactly these vendors and saves. page: the fields of a page opened before.
    def save_vendors(page: fields, **words)
      patch admin_shop_inventory_vendors_path, params: { vendors: page.each_with_index.to_h { |row, index| [ index.to_s, words[row["name"].to_sym] ? row.merge("not_suppliers" => "1") : row ] } }
    end

    it "lists the vendors of the compared products with what the catalogue shows of each, nothing ticked, and one save" do
      open_vendors

      expect(html.css("main h1").map(&:text)).to eq([ "Vendors" ])
      expect(vendors).to eq(
        "Nimbus Studio" => { "products" => "3 older products", "catalogue" => "3 listings", "word" => "not this supplier's: Nimbus Studio" },
        "Other Works" => { "products" => "1 older product", "catalogue" => "nothing under this name", "word" => "not this supplier's: Other Works" }
      )
      expect(ticks.values).to eq([ false, false ])
      expect(html.css("#vendors form").size).to eq(1)
      expect(html.at_css("#vendors form").then { |form| [ form["action"], form.at_css("input[name='_method']")["value"], form.at_css("input[type='submit']")["value"] ] })
        .to eq([ "/admin/shop_inventory/vendors", "patch", "Save the vendors" ])
      expect(text("#vendors")).to include("The shop as it was read 2026-12-17 10:00 UTC.").and include("Tick a vendor only when you know its products come from somewhere else.")
      expect(html.at_css("#vendors tbody a")["href"]).to eq("/admin/shop_inventory?tab=older&vendor=Nimbus+Studio#list")
    end

    it "saves a tick with who and when, and the vendor's products are then not this supplier's" do
      before = everything_else
      save_vendors("Other Works": true)

      expect(response).to redirect_to("/admin/shop_inventory/vendors")
      expect(VendorDecision.sole).to have_attributes(vendor: "Other Works", not_suppliers: true, decided_by: "anna@example.com", created_at: now)
      expect(everything_else).to eq(before)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
      expect(enqueued_jobs).to be_empty
      follow_redirect!
      expect(flash_text).to eq("Saved: 1 vendor marked as not this supplier's.")
      expect(ticks).to eq("Nimbus Studio" => false, "Other Works" => true)
      expect(vendors["Other Works"]["word"]).to eq("not this supplier's: Other Works ticked by anna@example.com, 2026-12-24 10:00 UTC")

      open_page(tab: "not_suppliers")
      expect(tabs).to include("Not this supplier's" => 1, "Not clear" => 1)
      expect(why(4)).to eq("The vendor “Other Works” is marked as not this supplier's (anna@example.com, 2026-12-24 10:00 UTC). It is not compared, and no later step touches it. To change that, untick the vendor on the vendors' page.")
      expect(html.css("form#decisions, input[type='radio']")).to be_empty
      expect(html.at_css("#list > p a")["href"]).to eq("/admin/shop_inventory/vendors")
    end

    it "saves only what changed, and a tick that is removed as a row of its own" do
      save_vendors("Other Works": true)
      save_vendors("Other Works": true)
      follow_redirect!
      expect(flash_text).to eq(Admin::InventoryVendorsController::NOTHING)

      save_vendors("Nimbus Studio": true)
      follow_redirect!
      expect(flash_text).to eq("Saved: 1 vendor marked as not this supplier's; 1 vendor taken back: its products are compared again.")
      expect(VendorDecision.order(:id).pluck(:vendor, :not_suppliers)).to eq([ [ "Other Works", true ], [ "Nimbus Studio", true ], [ "Other Works", false ] ])
      expect(vendors["Other Works"]["word"]).to end_with("tick removed by anna@example.com, 2026-12-24 10:00 UTC")
    end

    it "writes only the ticks the person changed: a page opened earlier takes back nothing somebody else said since" do
      earlier = fields
      expect(earlier).to eq([ { "name" => "Nimbus Studio", "was" => "" }, { "name" => "Other Works", "was" => "" } ])
      save_vendors("Other Works": true)
      expect(fields.last).to eq("name" => "Other Works", "was" => "1")

      save_vendors(page: earlier, "Nimbus Studio": true)

      expect(VendorDecision.order(:id).pluck(:vendor, :not_suppliers)).to eq([ [ "Other Works", true ], [ "Nimbus Studio", true ] ])
      open_vendors
      expect(ticks.values).to eq([ true, true ])
    end

    it "keeps a ticked vendor on the page while the reading has no product of it" do
      save_vendors("Other Works": true)
      ShopInventoryReading.current.update_columns(state: "replaced")
      store_inventory(rows.first(3), at: now)
      open_vendors

      expect(vendors.keys).to eq([ "Nimbus Studio", "Other Works" ])
      expect(vendors["Other Works"]).to include("products" => "0 older products")
      expect(ticks["Other Works"]).to be(true)
    end

    it "takes a word only for a vendor it lists, and nothing that is not a form's entry" do
      patch admin_shop_inventory_vendors_path, params: { vendors: { "0" => { name: "Unheard Of", not_suppliers: "1" }, "1" => "Other Works", "2" => { name: [ "Other Works" ], not_suppliers: "1" }, "3" => { name: "Nimbus Studio", was: "", not_suppliers: "0" } } }
      patch admin_shop_inventory_vendors_path, params: { vendors: "Other Works" }

      expect(VendorDecision.count).to eq(0)
    end

    it "says that the column cannot say anything where the catalogue was not read twice" do
      walks.last.update_columns(cards_not_kept: 1)
      open_vendors

      expect(vendors.values.map { |cells| cells["catalogue"] }).to eq([ "not known yet", "not known yet" ])
      expect(text("#vendors")).to include("The supplier's catalogue has not been read completely twice in the last 30 days, so the column “On the catalogue” cannot say how many listings it shows of a vendor.")
    end

    it "says so where the shop was not read, and saves nothing then" do
      ShopInventoryReading.update_all(state: "replaced")
      open_vendors
      expect(text("#vendors")).to eq("The shop's inventory was not read yet, so there is no vendor to show. Open Shop inventory and press “Read the shop's inventory” first.")

      save_vendors("Other Works": true)
      follow_redirect!
      expect(flash_text).to eq(Admin::InventoryVendorsController::NO_READING)
      expect(VendorDecision.count).to eq(0)
    end

    it "logs who saved and how many, and no vendor's name" do
      events = []
      allow(EventLog).to receive(:info) { |name, **payload| events << [ name, payload ] }
      save_vendors("Other Works": true)

      expect(events.select { |name, _| name.start_with?("inventory.") }).to eq([ [ "inventory.vendors_decided", { admin: admin.id, changed: 1 } ] ])
    end
  end

  it "asks nobody and writes nothing to show the page and the vendors' page" do
    before = [ everything_else, OlderProductDecision.count, VendorDecision.count ]

    %w[still_listed no_longer_listed not_clear left_out not_suppliers older].each { |tab| open_page(tab: tab) }
    get admin_shop_inventory_vendors_path

    expect([ everything_else, OlderProductDecision.count, VendorDecision.count ]).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    expect(enqueued_jobs).to be_empty
  end
end
