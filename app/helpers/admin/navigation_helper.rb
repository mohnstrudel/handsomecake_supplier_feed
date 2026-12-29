module Admin
  # The sidebar of the admin interface: its entries, and which one a page
  # marks. To add, move or rename an entry, change ENTRIES; the rail and the
  # drawer draw what stands here, and the bar of a narrow screen what BAR names.
  module NavigationHelper
    # label: the entry's name. icon: its icon (Admin::IconHelper), none for a
    # view under an entry. route: the path helper it leads to. marks: the pages
    # it is marked on, each a controller ("imports") or one action of one
    # ("products#index").
    Entry = Data.define(:label, :icon, :route, :marks, :children) do
      def initialize(label:, route:, icon: nil, marks: [], children: [])
        super(label:, icon:, route:, marks: marks.freeze, children: children.freeze)
      end

      def marks?(page) = marks.include?(page)
    end

    ENTRIES = [
      Entry.new(label: "Dashboard", icon: "house", route: :admin_root_path, marks: %w[dashboard]),
      # A product's own pages mark "Products" itself: they belong to neither view alone.
      Entry.new(
        label: "Products", icon: "package", route: :admin_imports_path, marks: %w[products preparations shop],
        children: [
          Entry.new(label: "Shop import", route: :admin_imports_path, marks: %w[imports franchises option_words description_instructions]),
          Entry.new(label: "Supplier catalog", route: :admin_products_path, marks: %w[products#index products#new products#create]),
          Entry.new(label: "Shop inventory", route: :admin_shop_inventory_path, marks: %w[shop_inventory inventory_model inventory_vendors inventory_files stock_take_ins stock_take_overs])
        ]
      ),
      Entry.new(
        label: "Synchronisation", icon: "refresh-cw", route: :admin_sync_runs_path,
        children: [
          Entry.new(label: "Supplier syncs", route: :admin_sync_runs_path, marks: %w[sync_runs]),
          Entry.new(label: "Scheduled runs", route: :admin_import_runs_path, marks: %w[import_runs]),
          Entry.new(label: "Purchases", route: :admin_storemate_uploads_path, marks: %w[storemate_uploads])
        ]
      ),
      Entry.new(label: "Connected apps", icon: "layout-grid", route: :admin_connected_apps_path, marks: %w[connected_apps]),
      Entry.new(label: "Settings", icon: "settings", route: :admin_settings_path, marks: %w[settings])
    ].freeze

    # Every entry, the views under an entry after it.
    ALL = ENTRIES.flat_map { |entry| [ entry, *entry.children ] }.freeze

    # The bar at the foot of a narrow screen: the four pages used most.
    # entries: the labels of the entries whose pages it is lit on. Every
    # other page is behind "Menu".
    BarItem = Data.define(:label, :icon, :route, :entries)
    BAR = [
      BarItem.new(label: "Dashboard", icon: "house", route: :admin_root_path, entries: %w[Dashboard].freeze),
      BarItem.new(label: "Products", icon: "package", route: :admin_imports_path, entries: [ "Products", "Shop import", "Supplier catalog", "Shop inventory" ].freeze),
      BarItem.new(label: "Runs", icon: "refresh-cw", route: :admin_sync_runs_path, entries: [ "Synchronisation", "Supplier syncs", "Scheduled runs" ].freeze),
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
      ALL.find { |entry| entry.marks?("#{controller}##{action}") } || ALL.find { |entry| entry.marks?(controller.to_s) }
    end

    # A row of the rail. The marked one carries aria-current="page"; an
    # entry whose view is marked is drawn as open, without the mark. A click
    # closes the drawer.
    def navigation_link(entry, marked = marked_entry, child: false)
      link_to safe_join([ (icon(entry.icon) if entry.icon), tag.span(entry.label) ].compact), public_send(entry.route),
              class: [ "nav-item", ("nav-item-child" if child) ], aria: { current: ("page" if entry == marked) },
              data: { open: (true if entry.children.include?(marked)), action: "sidebar#close" }
    end

    # An entry of the bar: "page" on the page it leads to, "true" on the
    # other pages it stands for.
    def navigation_bar_link(item, marked = marked_entry)
      current = if item.entries.include?(marked&.label) then marked.route == item.route ? "page" : "true" end
      link_to safe_join([ icon(item.icon), tag.span(item.label) ]), public_send(item.route), class: "phonebar-item", aria: { current: current }
    end
  end
end
