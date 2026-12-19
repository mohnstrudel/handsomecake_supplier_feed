module Admin
  # The status tabs, the chips of the filters that are set, "Clear all" and
  # the switch between the two product lists (#77, PR 3; docs/design/README.md,
  # "The lists"). What is set and what is counted is the list's reader's
  # (Admin::ImportList, Admin::CatalogList); this words it and builds the
  # addresses. Every address is the page's own query with the page number
  # dropped: a list whose filter changes starts again at its first page.
  # A tab, a chip and "Clear all" change what the form outside the list
  # holds, so they load the whole page (data-turbo-frame="_top").
  module FiltersHelper
    include UiHelper

    # The tabs of a list's main status filter (owner, decision W): "All" and
    # one per status, each with the number a click on it lists. labels:
    # { value => words }, in their order.
    def filter_tabs(counts, total, param:, labels:, current:, label:)
      tabs = [ [ "All", nil, total ] ] + labels.map { |value, words| [ words, value, counts.fetch(value, 0) ] }
      tag.nav(class: "tabs", aria: { label: label }) do
        safe_join(tabs.map do |words, value, count|
          link_to query_address(param => value), class: "tab", aria: { current: ("true" if current == value) }, data: { turbo_frame: "_top" } do
            safe_join([ words, tag.span(number_with_delimiter(count), class: "tab-count") ], " ")
          end
        end)
      end
    end

    # One chip per filter that is set (active: { param => value }, in the
    # reader's order): "Label: value", a link that removes that filter and
    # keeps every other. words: { param => [label, { value => words } or nil] }.
    # Each has the ID "<param>-filter" (#draft-filter, #stock-filter,
    # #activation-filter, as the scheduled run's pages link to them).
    def filter_chips(active, words)
      safe_join(active.map do |param, value|
        label, values = words.fetch(param)
        text = "#{label}: #{values ? values.fetch(value, value) : value.to_s.truncate(40)}"
        link_to query_address(param => nil), class: "chip", id: "#{param}-filter", title: ("#{label}: #{value}" if value.to_s.length > 40),
                                              data: { turbo_frame: "_top" } do
          safe_join([ tag.span("Remove filter ", class: "sr-only"), text, icon("x") ])
        end
      end, " ")
    end

    # Back to the list as it opens: no filter, no tab, and the default order (the old "Reset" dropped the sort too).
    # The layout, list or grid, is the browser's and stays.
    def clear_all
      link_to "Clear all", request.path, class: "rounded text-sm font-semibold text-primary hover:underline", data: { turbo_frame: "_top" }
    end

    # The switch between the two lists (owner, decision X): the other list
    # gets the search and "in the shop" (yes or no), which both lists know
    # alike (compatible of the reader), and nothing else.
    def list_switch(current, compatible)
      lists = { imports: [ "Shop import", admin_imports_path(compatible) ], catalog: [ "Supplier catalog", admin_products_path(compatible) ] }
      raise ArgumentError, "No list is named #{current.inspect}." unless lists.key?(current)

      tag.nav(class: "segmented", aria: { label: "Product lists" }) do
        safe_join(lists.map do |name, (words, path)|
          link_to words, path, class: "segmented-item", aria: { current: ("true" if name == current) }
        end)
      end
    end
  end
end
