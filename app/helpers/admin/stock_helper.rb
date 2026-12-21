module Admin
  # How the stock of a variant reads in the "Shop" section (docs/SHOPIFY.md, "Stock").
  module StockHelper
    SUPPLIER_KINDS = { can_deliver: "delivers", sold_out: "sold out", closed: "listing closed or gone", unknown: "not known" }.freeze

    def stock_supplier_text(state)
      said = [ SUPPLIER_KINDS.fetch(state.kind, state.kind.to_s), ("#{state.quantity} stated" unless state.quantity.nil?) ].compact.join(", ")
      safe_join([
        tag.span(said, class: state.can_deliver? ? "text-ink" : "text-review-ink", title: state.detail),
        tag.span(state.read_at ? timestamp(state.read_at) : "never read", class: "block text-muted")
      ])
    end

    DISCOUNT_STATES = {
      "waiting" => [ "waiting for a run", :info ], "in_shop" => [ "in the shop", :good ], "over_in_shop" => [ "over, still in the shop", :warn ],
      "lapsed" => [ "over before a run wrote it", :neutral ], "closed" => [ "closed", :neutral ]
    }.freeze

    # What a discount is on that day (Discount#state), with since when.
    def discount_state_text(discount, day)
      state = discount.state(day)
      text, tone = DISCOUNT_STATES.fetch(state)
      since = case state
      when "in_shop" then timestamp(discount.written_at)
      when "over_in_shop" then discount.over_from&.iso8601
      end
      safe_join([ badge(text, tone), (tag.span(safe_join([ "since", since ], " "), class: "text-xs text-muted") if since) ].compact, " ")
    end

    def stock_rule_text(row)
      decision = row.decision
      return tag.span("the shop's: not taken over", class: "text-muted") if decision.nil?

      why = tag.span(Stock::Policy::REASONS.fetch(decision.reason, decision.reason), class: "block text-muted")
      what = if row.due? then tag.span("#{row.available} → #{decision.target}", class: "font-semibold text-review-ink")
      elsif decision.leaves? then tag.span("left as it is", class: "font-semibold")
      else tag.span(decision.target.to_s, class: "font-semibold tabular-nums")
      end
      safe_join([ what, why ])
    end
  end
end
