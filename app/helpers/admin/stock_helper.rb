module Admin
  # How the stock of a variant reads in the "Shop" section (docs/SHOPIFY.md, "Stock").
  module StockHelper
    SUPPLIER_KINDS = { can_deliver: "delivers", sold_out: "sold out", closed: "listing closed or gone", unknown: "not known" }.freeze

    def stock_supplier_text(state)
      said = [ SUPPLIER_KINDS.fetch(state.kind, state.kind.to_s), ("#{state.quantity} stated" unless state.quantity.nil?) ].compact.join(", ")
      safe_join([
        tag.span(said, class: state.can_deliver? ? "text-zinc-700" : "text-amber-700", title: state.detail),
        tag.span(state.read_at ? timestamp(state.read_at) : "never read", class: "block text-zinc-500")
      ])
    end

    def stock_rule_text(row)
      decision = row.decision
      return tag.span("the shop's: not taken over", class: "text-zinc-500") if decision.nil?

      why = tag.span(Stock::Policy::REASONS.fetch(decision.reason, decision.reason), class: "block text-zinc-500")
      what = if row.due? then tag.span("#{row.available} → #{decision.target}", class: "font-medium text-amber-800")
      elsif decision.leaves? then tag.span("left as it is", class: "font-medium")
      else tag.span(decision.target.to_s, class: "font-medium tabular-nums")
      end
      safe_join([ what, why ])
    end
  end
end
