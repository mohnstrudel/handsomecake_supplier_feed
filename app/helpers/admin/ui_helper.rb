module Admin
  module UiHelper
    TONES = {
      neutral: "bg-zinc-100 text-zinc-700 ring-zinc-200",
      good: "bg-emerald-50 text-emerald-700 ring-emerald-200",
      warn: "bg-amber-50 text-amber-800 ring-amber-200",
      bad: "bg-rose-50 text-rose-700 ring-rose-200",
      info: "bg-sky-50 text-sky-700 ring-sky-200"
    }.freeze

    STATUS_TONES = {
      "complete" => :good, "succeeded" => :good, "verified" => :good, "in_stock" => :good,
      "partial" => :warn, "pending" => :info, "running" => :info, "preorder" => :info, "skipped" => :neutral,
      "interrupted" => :warn, "unverified" => :neutral, "out_of_stock" => :warn, "unknown" => :neutral,
      "failed" => :bad, "blocked" => :bad, "discontinued" => :bad, "error" => :bad, "review" => :warn, "info" => :neutral,
      # The import layer: states of a prepared product, its variants, images and model calls.
      "new" => :neutral, "waiting" => :info, "ready" => :good, "excluded" => :bad, "paused" => :warn, "eligible" => :good,
      "manual_review" => :warn, "undecided" => :neutral, "approved" => :good, "active" => :good, "withdrawn" => :neutral,
      "calculated" => :good, "manual" => :info, "manual_required" => :warn, "unavailable" => :bad,
      "cached" => :neutral, "refused" => :warn, "reserved" => :info, "confirmed" => :good, "proposed" => :warn,
      # Pushes to the shop.
      "planned" => :info, "done" => :good, "incomplete" => :warn,
      # Scheduled runs of the import.
      "time_box" => :warn
    }.freeze

    def badge(text, tone = nil)
      tone ||= STATUS_TONES.fetch(text.to_s, :neutral)
      tag.span(text.to_s.tr("_", " "), class: "inline-flex items-center rounded-md px-2 py-0.5 text-xs font-medium ring-1 ring-inset #{TONES.fetch(tone)}")
    end

    def money(amount, currency = nil)
      return tag.span("unknown", class: "text-rose-600") if amount.nil?

      safe_join([ number_with_precision(amount, precision: 2, delimiter: ","), currency ].compact, " ")
    end

    def price_range(product)
      return tag.span("unknown", class: "text-rose-600") if product.min_full_price.nil?

      low = number_with_precision(product.min_full_price, precision: 2, delimiter: ",")
      high = number_with_precision(product.max_full_price, precision: 2, delimiter: ",")
      [ low == high ? low : "#{low} – #{high}", product.currency ].compact.join(" ")
    end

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

    def sort_link(label, key)
      active = @sort == key
      direction = active && @direction == "desc" ? "asc" : "desc"
      arrow = active ? (@direction == "asc" ? " ↑" : " ↓") : ""
      link_to "#{label}#{arrow}", url_for(request.query_parameters.merge(sort: key, direction: direction, page: nil)),
              class: "hover:text-zinc-900 #{active ? 'text-zinc-900' : ''}", data: { turbo_action: "advance" }
    end

    def nav_link(label, path, active:)
      link_to label, path, class: "rounded-md px-3 py-1.5 text-sm font-medium #{active ? 'bg-zinc-900 text-white' : 'text-zinc-600 hover:bg-zinc-100 hover:text-zinc-900'}"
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
