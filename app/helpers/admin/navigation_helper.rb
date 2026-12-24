module Admin
  # The sidebar of the admin interface: its entries, and which one a page
  # marks. To add, move or rename an entry, change ENTRIES; the sidebar, the
  # drawer and the rail draw what stands here.
  module NavigationHelper
    # label: the entry's name. icon: its icon (Admin::IconHelper), none for a
    # view under an entry. route: the path helper it leads to. marks: the pages
    # it is marked on, each a controller ("imports") or one action of one
    # ("products#index"). divider: a line above it.
    Entry = Data.define(:label, :icon, :route, :marks, :children, :divider) do
      def initialize(label:, route:, icon: nil, marks: [], children: [], divider: false)
        super(label:, icon:, route:, marks: marks.freeze, children: children.freeze, divider:)
      end

      def marks?(page) = marks.include?(page)
    end

    ENTRIES = [
      Entry.new(label: "Dashboard", icon: "house", route: :admin_root_path, marks: %w[dashboard]),
      # A product's own pages mark "Products" itself: they belong to neither view alone.
      Entry.new(
        label: "Products", icon: "package", route: :admin_imports_path, marks: %w[products preparations shop],
        children: [
          Entry.new(label: "Shop import", route: :admin_imports_path, marks: %w[imports franchises description_instructions]),
          Entry.new(label: "Supplier catalog", route: :admin_products_path, marks: %w[products#index products#new products#create]),
          Entry.new(label: "Shop inventory", route: :admin_shop_inventory_path, marks: %w[shop_inventory inventory_vendors inventory_files])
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
      Entry.new(label: "Settings", icon: "settings", route: :admin_settings_path, marks: %w[settings], divider: true)
    ].freeze

    # Every entry, the views under an entry after it.
    ALL = ENTRIES.flat_map { |entry| [ entry, *entry.children ] }.freeze

    def navigation_entries = ENTRIES

    # The one entry the page of this controller and action marks, or nil for a
    # page the sidebar does not know. One action of a controller goes before
    # the controller as a whole: the catalog is "products#index", a product's
    # page is any other action of "products".
    def marked_entry(controller = controller_name, action = action_name)
      ALL.find { |entry| entry.marks?("#{controller}##{action}") } || ALL.find { |entry| entry.marks?(controller.to_s) }
    end

    # Whether the views under an entry show: on its own pages and on theirs.
    def navigation_open?(entry, marked = marked_entry)
      entry.children.any? && (entry == marked || entry.children.include?(marked))
    end

    # A row of the sidebar. The marked one carries aria-current="page"; an
    # entry whose view is marked is drawn as open, without the mark. `data-tip`
    # is the name the rail shows beside the icon. A click closes the drawer.
    def navigation_link(entry, marked = marked_entry, child: false)
      label = tag.span(entry.label, class: ("lg:rail:sr-only" unless child))
      link_to safe_join([ (icon(entry.icon) if entry.icon), label ].compact), public_send(entry.route),
              class: [ "nav-item", ("nav-item-child" if child) ], aria: { current: ("page" if entry == marked) },
              data: { tip: (entry.label unless child), open: (true if entry.children.include?(marked)), action: "sidebar#close" }
    end
  end
end
