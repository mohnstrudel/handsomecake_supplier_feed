module Admin
  # The sidebar of the admin interface: its entries, and which one a page
  # marks. To add, move or rename an entry, change ENTRIES; the rail and the
  # drawer draw what stands here, and the bar of a narrow screen what BAR names.
  module NavigationHelper
    # label: the entry's name. icon: its icon (Admin::IconHelper). route: the
    # path helper it leads to. marks: the pages it is marked on, each a
    # controller ("imports") or one action of one ("products#index").
    Entry = Data.define(:label, :icon, :route, :marks) do
      def initialize(label:, icon:, route:, marks:) = super(label:, icon:, route:, marks: marks.freeze)

      def marks?(page) = marks.include?(page)
    end

    # All on one level, each with its icon; "Products" was called "Shop import"
    # and "Stock sync" "Shop inventory" before (owner, 2026-12-30, #181): no
    # heading, which would look like a menu that folds.
    ENTRIES = [
      Entry.new(label: "Dashboard", icon: "house", route: :admin_root_path, marks: %w[dashboard]),
      # A product's own pages belong to the list of prepared products.
      Entry.new(label: "Products", icon: "package", route: :admin_imports_path, marks: %w[imports franchises option_words discounts description_instructions products preparations shop]),
      Entry.new(label: "Supplier catalog", icon: "list", route: :admin_products_path, marks: %w[products#index products#new products#create]),
      Entry.new(label: "Stock sync", icon: "shopping-bag", route: :admin_shop_inventory_path, marks: %w[shop_inventory inventory_model inventory_vendors inventory_files stock_take_ins stock_take_overs]),
      Entry.new(label: "Supplier syncs", icon: "refresh-cw", route: :admin_sync_runs_path, marks: %w[sync_runs]),
      Entry.new(label: "Scheduled runs", icon: "calendar", route: :admin_import_runs_path, marks: %w[import_runs]),
      Entry.new(label: "Purchases", icon: "truck", route: :admin_storemate_uploads_path, marks: %w[storemate_uploads storemate_readings storemate_counts]),
      Entry.new(label: "Connected apps", icon: "layout-grid", route: :admin_connected_apps_path, marks: %w[connected_apps]),
      Entry.new(label: "Settings", icon: "settings", route: :admin_settings_path, marks: %w[settings])
    ].freeze

    # The bar at the foot of a narrow screen: the four pages used most.
    # entries: the labels of the entries whose pages it is lit on. Every
    # other page is behind "Menu".
    BarItem = Data.define(:label, :icon, :route, :entries)
    BAR = [
      BarItem.new(label: "Dashboard", icon: "house", route: :admin_root_path, entries: %w[Dashboard].freeze),
      BarItem.new(label: "Products", icon: "package", route: :admin_imports_path, entries: [ "Products", "Supplier catalog", "Stock sync" ].freeze),
      BarItem.new(label: "Runs", icon: "refresh-cw", route: :admin_sync_runs_path, entries: [ "Supplier syncs", "Scheduled runs" ].freeze),
      BarItem.new(label: "Purchases", icon: "truck", route: :admin_storemate_uploads_path, entries: %w[Purchases].freeze)
    ].freeze

    # The sample disc of each ground (components/frame.css), by AdminUser::GROUNDS.
    GROUND_SAMPLES = { "cream" => "ground-sample-cream", "sage" => "ground-sample-sage", "mist" => "ground-sample-mist" }.freeze

    def navigation_entries = ENTRIES
    def navigation_bar = BAR

    # The one entry the page of this controller and action marks, or nil for a
    # page the sidebar does not know. One action of a controller goes before
    # the controller as a whole: the catalog is "products#index", a product's
    # page is any other action of "products".
    def marked_entry(controller = controller_name, action = action_name)
      ENTRIES.find { |entry| entry.marks?("#{controller}##{action}") } || ENTRIES.find { |entry| entry.marks?(controller.to_s) }
    end

    # A row of the rail. The marked one carries aria-current="page". A click
    # closes the drawer.
    def navigation_link(entry, marked = marked_entry)
      link_to safe_join([ icon(entry.icon), tag.span(entry.label) ]), public_send(entry.route),
              class: "nav-item", aria: { current: ("page" if entry == marked) }, data: { action: "sidebar#close" }
    end

    # An entry of the bar: "page" on the page it leads to, "true" on the
    # other pages it stands for.
    def navigation_bar_link(item, marked = marked_entry)
      current = if item.entries.include?(marked&.label) then marked.route == item.route ? "page" : "true" end
      link_to safe_join([ icon(item.icon), tag.span(item.label) ]), public_send(item.route), class: "phonebar-item", aria: { current: current }
    end
  end
end
