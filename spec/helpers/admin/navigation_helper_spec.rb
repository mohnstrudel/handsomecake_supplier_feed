require "rails_helper"

# The entries of the rail and the one a page marks (#77, PR 1), and the bar of a narrow screen (#111).
RSpec.describe Admin::NavigationHelper, type: :helper do
  before { helper.extend(Admin::IconHelper) }

  def marked(controller, action = "index") = helper.marked_entry(controller, action)&.label
  def link(html) = Nokogiri::HTML5.fragment(html).at_css("a")

  describe "the entries" do
    it "are five, in their order" do
      expect(helper.navigation_entries.map(&:label)).to eq([ "Dashboard", "Products", "Synchronisation", "Connected apps", "Settings" ])
    end

    it "have the three views of the products and the three of the synchronisation under them" do
      views = helper.navigation_entries.to_h { |entry| [ entry.label, entry.children.map(&:label) ] }

      expect(views).to eq(
        "Dashboard" => [], "Products" => [ "Shop import", "Supplier catalog", "Shop inventory" ], "Synchronisation" => [ "Supplier syncs", "Scheduled runs", "Purchases" ],
        "Connected apps" => [], "Settings" => []
      )
    end

    it "each have an icon the helper draws, and a view under an entry has none" do
      described_class::ENTRIES.each do |entry|
        expect(Admin::IconHelper::ICONS).to have_key(entry.icon), "#{entry.label} names the icon #{entry.icon.inspect}"
        expect(entry.children.map(&:icon).compact).to be_empty
      end
    end

    it "each lead to their own page" do
      leads = described_class::ALL.map { |entry| [ entry.label, helper.public_send(entry.route) ] }

      expect(leads).to eq(
        [
          [ "Dashboard", "/admin" ],
          [ "Products", "/admin/imports" ], [ "Shop import", "/admin/imports" ], [ "Supplier catalog", "/admin/products" ],
          [ "Shop inventory", "/admin/shop_inventory" ],
          [ "Synchronisation", "/admin/sync_runs" ], [ "Supplier syncs", "/admin/sync_runs" ], [ "Scheduled runs", "/admin/import_runs" ],
          [ "Purchases", "/admin/storemate_uploads" ],
          [ "Connected apps", "/admin/connected_apps" ],
          [ "Settings", "/admin/settings" ]
        ]
      )
    end

    it "draws each with the address it leads to" do
      described_class::ALL.each do |entry|
        expect(link(helper.navigation_link(entry, nil))["href"]).to eq(helper.public_send(entry.route)), entry.label
      end
    end

    it "mark no page twice" do
      marks = described_class::ALL.flat_map(&:marks)

      expect(marks).to eq(marks.uniq)
    end
  end

  describe "#marked_entry" do
    it "marks the entry of a page" do
      expect(marked("dashboard", "show")).to eq("Dashboard")
      expect(marked("imports")).to eq("Shop import")
      expect(marked("franchises")).to eq("Shop import")
      expect(marked("description_instructions", "show")).to eq("Shop import")
      expect(marked("sync_runs")).to eq("Supplier syncs")
      expect(marked("sync_runs", "show")).to eq("Supplier syncs")
      expect(marked("import_runs")).to eq("Scheduled runs")
      expect(marked("storemate_uploads", "show")).to eq("Purchases")
      expect(marked("shop_inventory", "show")).to eq("Shop inventory")
      expect(marked("shop", "confirm")).to eq("Products")
      expect(marked("connected_apps", "edit")).to eq("Connected apps")
      expect(marked("settings", "takeover")).to eq("Settings")
    end

    it "marks the catalog for the list of the supplier's products and for an import by URL, and Products for a product's own pages" do
      expect(marked("products", "index")).to eq("Supplier catalog")
      expect(marked("products", "new")).to eq("Supplier catalog")
      expect(marked("products", "create")).to eq("Supplier catalog")
      expect(marked("products", "show")).to eq("Products")
      expect(marked("products", "history")).to eq("Products")
      expect(marked("preparations", "show")).to eq("Products")
      expect(marked("shop", "confirm")).to eq("Products")
    end

    it "marks nothing for a page the sidebar does not know" do
      expect(marked("sessions", "new")).to be_nil
      expect(marked("authorizations", "new")).to be_nil
    end
  end

  describe "the bar of a narrow screen" do
    def bar(page) = helper.navigation_bar.map { |item| link(helper.navigation_bar_link(item, page && helper.marked_entry(*page))) }

    it "has four pages, each with an icon the helper draws and its address" do
      expect(bar(nil).map { |item| [ item.text, item["href"], item["class"], item.css("svg[aria-hidden='true']").size ] }).to eq(
        [ [ "Dashboard", "/admin", "phonebar-item", 1 ], [ "Products", "/admin/imports", "phonebar-item", 1 ],
          [ "Runs", "/admin/sync_runs", "phonebar-item", 1 ], [ "Purchases", "/admin/storemate_uploads", "phonebar-item", 1 ] ]
      )
      expect(bar(nil).map { |item| item["aria-current"] }).to eq([ nil ] * 4)
    end

    it "names entries of the rail only, each at most once" do
      named = described_class::BAR.flat_map(&:entries)

      expect(named - described_class::ALL.map(&:label)).to be_empty
      expect(named).to eq(named.uniq)
    end

    it "says page on the page it leads to, true on the others it stands for, and nothing on the rest" do
      marks = ->(*page) { bar(page).map { |item| item["aria-current"] } }

      expect(marks.call("dashboard", "show")).to eq([ "page", nil, nil, nil ])
      expect(marks.call("imports", "index")).to eq([ nil, "page", nil, nil ])
      expect(marks.call("shop_inventory", "show")).to eq([ nil, "true", nil, nil ])
      expect(marks.call("import_runs", "index")).to eq([ nil, nil, "true", nil ])
      expect(marks.call("storemate_uploads", "index")).to eq([ nil, nil, nil, "page" ])
      expect(marks.call("settings", "index")).to eq([ nil ] * 4)
    end
  end

  it "has a sample for each ground a person chooses among" do
    expect(described_class::GROUND_SAMPLES.keys).to eq(AdminUser::GROUNDS)
  end

  describe "#navigation_link" do
    let(:products) { described_class::ENTRIES.find { |entry| entry.label == "Products" } }
    let(:shop_import) { products.children.first }

    it "draws an entry with its icon and its name" do
      entry = link(helper.navigation_link(products, nil))

      expect(entry.to_h).to include("href" => "/admin/imports", "class" => "nav-item", "data-action" => "sidebar#close")
      expect(entry.to_h.keys).not_to include("aria-current", "data-open")
      expect(entry.text).to eq("Products")
      expect(entry.css("svg").size).to eq(1)
      expect(entry.at_css("svg")["aria-hidden"]).to eq("true")
    end

    it "marks the page's own entry with aria-current, and no other" do
      expect(link(helper.navigation_link(products, products))["aria-current"]).to eq("page")
      expect(link(helper.navigation_link(products, shop_import)).to_h.keys).not_to include("aria-current")
      expect(link(helper.navigation_link(shop_import, shop_import, child: true))["aria-current"]).to eq("page")
    end

    it "draws an entry whose view is marked as open, without the mark" do
      entry = link(helper.navigation_link(products, shop_import))

      expect(entry["data-open"]).to eq("true")
      expect(entry["aria-current"]).to be_nil
    end

    it "draws a view under an entry without an icon" do
      view = link(helper.navigation_link(shop_import, nil, child: true))

      expect(view["class"]).to eq("nav-item nav-item-child")
      expect(view.css("svg")).to be_empty
      expect(view.text).to eq("Shop import")
    end
  end
end
