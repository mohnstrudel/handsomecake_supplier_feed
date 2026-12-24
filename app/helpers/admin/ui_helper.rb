module Admin
  module UiHelper
    include IconHelper

    # The tones of a badge and the class of each (app/assets/tailwind/components/base.css):
    # a pill in the tone's soft colour with dark text. `ai` is for what a
    # model wrote or found, and nothing else; `accent`, petrol, for a word
    # that is no state.
    TONES = {
      neutral: "badge-neutral",
      good: "badge-success",
      warn: "badge-review",
      bad: "badge-error",
      info: "badge-info",
      ai: "badge-ai",
      accent: "badge-accent"
    }.freeze

    STATUS_TONES = {
      "complete" => :good, "succeeded" => :good, "verified" => :good, "in_stock" => :good,
      "partial" => :warn, "pending" => :info, "running" => :info, "preorder" => :info, "skipped" => :neutral,
      "interrupted" => :warn, "unverified" => :neutral, "out_of_stock" => :warn, "unknown" => :neutral,
      "failed" => :bad, "blocked" => :bad, "discontinued" => :bad, "error" => :bad, "review" => :warn, "info" => :neutral,
      # The import layer: states of a prepared product, its variants, images and model calls.
      "new" => :neutral, "waiting" => :info, "ready" => :good, "excluded" => :bad, "paused" => :warn, "stock_only" => :neutral, "eligible" => :good,
      "manual_review" => :warn, "undecided" => :neutral, "approved" => :good, "active" => :good, "withdrawn" => :neutral,
      "calculated" => :good, "manual" => :info, "manual_required" => :warn, "unavailable" => :bad,
      "cached" => :neutral, "refused" => :warn, "reserved" => :info, "confirmed" => :good, "proposed" => :warn,
      # Pushes to the shop.
      "planned" => :info, "done" => :good, "incomplete" => :warn,
      # Scheduled runs of the import.
      "time_box" => :warn
    }.freeze

    # A status as text on its tone's colour, with an icon where one helps. The
    # text says what the status is; the colour and the icon only support it.
    def badge(text, tone = nil, icon: nil)
      tone ||= STATUS_TONES.fetch(text.to_s, :neutral)
      label = text.to_s.tr("_", " ")
      tag.span(icon ? safe_join([ icon(icon), label ]) : label, class: "badge #{TONES.fetch(tone)}")
    end

    # A price that is not known is said in words, in the colour of an error: never a 0 (rule 2).
    UNKNOWN = "text-error-ink".freeze

    def money(amount, currency = nil)
      return tag.span("unknown", class: UNKNOWN) if amount.nil?

      safe_join([ number_with_precision(amount, precision: 2, delimiter: ","), currency ].compact, " ")
    end

    def price_range(product)
      return tag.span("unknown", class: UNKNOWN) if product.min_full_price.nil?

      low = number_with_precision(product.min_full_price, precision: 2, delimiter: ",")
      high = number_with_precision(product.max_full_price, precision: 2, delimiter: ",")
      [ low == high ? low : "#{low} – #{high}", product.currency ].compact.join(" ")
    end

    # How a calendar day is written: "03 Dec 2026", as local_time_controller.js
    # writes the day of a time ("03 Dec 2026, 19:47"), so that a day and a
    # time side by side read alike.
    DAY = "%d %b %Y".freeze

    def calendar_day(date) = date.strftime(DAY)

    # UTC in the markup; the "local-time" Stimulus controller re-renders it in the viewer's zone.
    def timestamp(time, fallback: "—")
      return fallback if time.blank?

      tag.time(time.utc.strftime("%Y-%m-%d %H:%M UTC"), datetime: time.utc.iso8601, title: time.utc.iso8601,
               data: { controller: "local-time" }, class: "whitespace-nowrap tabular-nums")
    end

    def duration(milliseconds)
      return "—" if milliseconds.nil?

      seconds = milliseconds / 1000.0
      seconds < 60 ? "#{seconds.round(1)} s" : "#{(seconds / 60).floor} min #{(seconds % 60).round} s"
    end

    def dimensions_text(value)
      return nil unless value.is_a?(Hash)

      parts = { "height" => "H", "width" => "W", "depth" => "D", "length" => "L" }.filter_map { |key, label| value[key] && "#{label} #{value[key]}" }
      parts = [ Array(value["unlabeled"]).join(" × ") ] if parts.empty? && value["unlabeled"].present?
      parts.any? ? "#{parts.join(' · ')} cm" : nil
    end

    # The original supplier value behind a normalised attribute.
    def source_spec(product, key)
      labels = Suppliers::Fnc::ProductParser::LABELS[key] or return nil
      specs = product.source_values["specifications"] || {}
      specs.find { |label, _| labels.include?(label.to_s.downcase) }&.then { |label, value| "#{label}: #{value}" }
    end

    # The class of a page's <h1>: a name up to LARGE_TITLE characters is set
    # large, a longer one, as a supplier's title often is, smaller.
    LARGE_TITLE = 28

    def page_title_class(title) = title.to_s.length > LARGE_TITLE ? "page-title page-title-long" : "page-title"

    # The class of a title that may carry the tape (docs/design/README.md,
    # "Tape"): while something in its tile waits for a person, and never
    # otherwise. inside: the tile has its room at the sides itself, so the
    # title has none of its own.
    def tape_title(waiting, inside: false)
      return inside ? "card-title p-0" : "card-title" unless waiting

      inside ? "card-title tape tape-inside" : "card-title tape"
    end

    # The way back to the list or page above, over a page's title.
    def back_link(label, path)
      tag.div(class: "mb-3") do
        link_to safe_join([ icon("arrow-left"), label ]), path, class: "btn btn-secondary btn-sm"
      end
    end

    # A heading that sorts a list by its column: descending first, the other
    # way round on the second click. The order is a field of the form
    # outside the list as well, so the link loads the whole page.
    def sort_link(label, key)
      active = @sort == key
      direction = active && @direction == "desc" ? "asc" : "desc"
      arrow = icon(@direction == "asc" ? "arrow-up" : "arrow-down", class: "size-3.5") if active
      link_to safe_join([ label, arrow ].compact), query_address(sort: key, direction: direction),
              class: "inline-flex items-center gap-1 rounded hover:text-ink #{active ? 'text-ink' : 'text-muted'}", data: { turbo_frame: "_top", turbo_action: "advance" }
    end

    # The value of aria-sort for the heading of a column a list sorts by.
    def sort_state(key)
      return nil unless @sort == key

      @direction == "asc" ? "ascending" : "descending"
    end

    # The page's own address with some of its parameters changed; a blank
    # value drops one, and the page number is dropped unless it is the
    # change: a list whose filter or order changes starts at its first page.
    # A product list starts from the values its reader took (@list, #query
    # of Admin::ImportList and Admin::CatalogList), so that an address
    # carries no value the list ignored; another page from its query. Built
    # from the path and the query alone, so that no parameter can name
    # another host or route, as url_for would take "host" or "controller"
    # from the query.
    def query_address(changes = {})
      base = @list.respond_to?(:query) ? @list.query : request.query_parameters
      query = base.except("page").merge(changes.stringify_keys).compact_blank
      query.empty? ? request.path : "#{request.path}?#{query.to_query}"
    end

    # The letters in the round badge of the profile, from the e-mail address the
    # administrator signed in with: "anton.kostin@…" gives "AK", "owner@…" gives "OW".
    def initials(email)
      words = email.to_s.split("@").first.to_s.scan(/[[:alnum:]]+/)
      letters = words.size > 1 ? words.first(2).map { |word| word[0] }.join : words.first.to_s[0, 2]
      letters.upcase.presence || "?"
    end

    # A link that leaves the application, opened in a new tab. Only http(s)
    # targets become links: a stored value can never turn into a "javascript:" link.
    def external_link(label, url, **options)
      target = url.to_s
      return content_tag(:span, label, class: options[:class]) unless target.match?(%r{\Ahttps?://[^\s<>"]+\z}i)

      link_to label, target, target: "_blank", rel: "noopener noreferrer", **options
    end

    def pretty_json(value)
      JSON.pretty_generate(value)
    rescue JSON::GeneratorError
      value.inspect
    end

    def change_summary(change)
      previous, current = change.previous_value, change.new_value
      case change.change_type
      when "created" then "First extraction (#{current&.dig('variants')} variant(s), #{current&.dig('images')} image(s))"
      when "price_change", "availability_change", "attribute_change"
        old = previous.is_a?(Hash) && previous.key?("value") ? previous["value"] : previous
        new = current.is_a?(Hash) && current.key?("value") ? current["value"] : current
        "#{old.to_json.truncate(90)} → #{new.to_json.truncate(90)}"
      when "release_date_change" then "#{previous&.dig('raw') || '—'} → #{current&.dig('raw') || '—'}"
      when "gallery_change"
        "#{previous&.dig('count')} → #{current&.dig('count')} image(s); +#{Array(current&.dig('added')).size} / −#{Array(current&.dig('removed')).size}#{', reordered' if current&.dig('reordered')}"
      when "variant_added" then "Added #{current&.dig('name')}"
      when "variant_removed" then "Removed #{previous&.dig('name')}"
      when "source_url_change" then "#{previous} → #{current}"
      else ""
      end
    end
  end
end
