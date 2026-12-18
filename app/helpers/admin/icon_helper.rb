module Admin
  # The icons of the admin interface: fine outline icons, inline, so that an
  # icon costs no request and takes the colour of the text beside it.
  #
  # An icon is decoration: the text beside it, or the control's aria-label,
  # says what it is. So every icon is hidden from screen readers.
  module IconHelper
    # The shapes are copied from Lucide 1.94.0 (https://lucide.dev, ISC licence:
    # docs/design/LICENSES.md), each under its name there, unchanged. To add
    # one, copy what stands between <svg> and </svg> of its file in that
    # version. Nothing a person or a supplier wrote ever goes in here: the
    # markup is a constant of the code, which is why it may be marked safe.
    ICONS = {
      "arrow-right" => %(<path d="M5 12h14"/><path d="m12 5 7 7-7 7"/>),
      "check" => %(<path d="M20 6 9 17l-5-5"/>),
      "chevron-down" => %(<path d="m6 9 6 6 6-6"/>),
      "chevron-left" => %(<path d="m15 18-6-6 6-6"/>),
      "chevron-right" => %(<path d="m9 18 6-6-6-6"/>),
      "circle-exclamation-point" => %(<circle cx="12" cy="12" r="10"/><line x1="12" x2="12" y1="8" y2="12"/><line x1="12" x2="12.01" y1="16" y2="16"/>),
      "external-link" => %(<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>),
      "house" => %(<path d="M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8"/><path d="M3 10a2 2 0 0 1 .709-1.528l7-6a2 2 0 0 1 2.582 0l7 6A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>),
      "info" => %(<circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/>),
      "layout-grid" => %(<rect width="7" height="7" x="3" y="3" rx="1"/><rect width="7" height="7" x="14" y="3" rx="1"/><rect width="7" height="7" x="14" y="14" rx="1"/><rect width="7" height="7" x="3" y="14" rx="1"/>),
      "log-out" => %(<path d="m16 17 5-5-5-5"/><path d="M21 12H9"/><path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/>),
      "menu" => %(<path d="M4 5h16"/><path d="M4 12h16"/><path d="M4 19h16"/>),
      "package" => %(<path d="M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z"/><path d="M12 22V12"/><polyline points="3.29 7 12 12 20.71 7"/><path d="m7.5 4.27 9 5.15"/>),
      "panel-left-close" => %(<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M9 3v18"/><path d="m16 15-3-3 3-3"/>),
      "panel-left-open" => %(<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M9 3v18"/><path d="m14 9 3 3-3 3"/>),
      "plus" => %(<path d="M5 12h14"/><path d="M12 5v14"/>),
      "refresh-cw" => %(<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>),
      "settings" => %(<path d="M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915"/><circle cx="12" cy="12" r="3"/>),
      "triangle-exclamation-point" => %(<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>),
      "x" => %(<path d="M18 6 6 18"/><path d="m6 6 12 12"/>)
    }.freeze

    # The drawing of every icon: Lucide's, a little finer than its 2 px.
    FRAME = {
      viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": "1.75", "stroke-linecap": "round",
      "stroke-linejoin": "round", "aria-hidden": "true", focusable: "false"
    }.freeze

    # icon("house", class: "size-5"). An unknown name raises, so that a typo
    # fails a spec and not a page.
    def icon(name, **attributes)
      shapes = ICONS.fetch(name.to_s) { raise ArgumentError, "No icon named #{name.inspect}. The icons: #{ICONS.keys.join(', ')}" }

      tag.svg(shapes.html_safe, **FRAME, **attributes)
    end
  end
end
