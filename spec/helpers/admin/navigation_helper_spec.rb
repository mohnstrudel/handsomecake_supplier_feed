require "rails_helper"

# The entries of the sidebar and the one a page marks (#77, PR 1).
RSpec.describe Admin::NavigationHelper, type: :helper do
  before { helper.extend(Admin::IconHelper) }

  def marked(controller, action = "index") = helper.marked_entry(controller, action)&.label
  def link(html) = Nokogiri::HTML5.fragment(html).at_css("a")

  describe "the entries" do
    it "are five, in their order, with a line above the last" do
      expect(helper.navigation_entries.map(&:label)).to eq([ "Dashboard", "Products", "Synchronisation", "Connected apps", "Settings" ])
      expect(helper.navigation_entries.select(&:divider).map(&:label)).to eq([ "Settings" ])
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

  describe "#navigation_open?" do
    let(:products) { described_class::ENTRIES.find { |entry| entry.label == "Products" } }
    let(:synchronisation) { described_class::ENTRIES.find { |entry| entry.label == "Synchronisation" } }

    it "shows the views of an entry on its own pages and on theirs" do
      expect(helper.navigation_open?(products, helper.marked_entry("products", "show"))).to be(true)
      expect(helper.navigation_open?(products, helper.marked_entry("imports", "index"))).to be(true)
      expect(helper.navigation_open?(products, helper.marked_entry("sync_runs", "index"))).to be(false)
      expect(helper.navigation_open?(synchronisation, helper.marked_entry("import_runs", "index"))).to be(true)
      expect(helper.navigation_open?(synchronisation, helper.marked_entry("dashboard", "show"))).to be(false)
      expect(helper.navigation_open?(synchronisation, nil)).to be(false)
    end

    it "is never open for an entry without views" do
      settings = described_class::ENTRIES.last

      expect(helper.navigation_open?(settings, settings)).to be(false)
    end
  end

  describe "#navigation_link" do
    let(:products) { described_class::ENTRIES.find { |entry| entry.label == "Products" } }
    let(:shop_import) { products.children.first }

    it "draws an entry with its icon, its name and the name the rail shows" do
      entry = link(helper.navigation_link(products, nil))

      expect(entry.to_h).to include("href" => "/admin/imports", "class" => "nav-item", "data-tip" => "Products", "data-action" => "sidebar#close")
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

    it "draws a view under an entry without an icon and without a name for the rail" do
      view = link(helper.navigation_link(shop_import, nil, child: true))

      expect(view["class"]).to eq("nav-item nav-item-child")
      expect(view.css("svg")).to be_empty
      expect(view.to_h.keys).not_to include("data-tip")
      expect(view.text).to eq("Shop import")
    end
  end
end
