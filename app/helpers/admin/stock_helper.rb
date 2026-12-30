module Admin
  # How the stock of a variant reads in the "Shop" section (docs/SHOPIFY.md, "Stock").
  module StockHelper
    SUPPLIER_KINDS = { can_deliver: "delivers", sold_out: "sold out", closed: "listing closed or gone", unknown: "not known" }.freeze

    def stock_supplier_text(state)
      said = [ SUPPLIER_KINDS.fetch(state.kind, state.kind.to_s), ("#{state.quantity} stated" unless state.quantity.nil?) ].compact.join(", ")
      safe_join([
        tag.span(said, class: state.can_deliver? ? "text-ink" : "text-review-ink", title: state.detail),
        tag.span(state.read_at ? timestamp(state.read_at) : "never read", class: "block text-muted"),
        (tag.span(state.detail, class: "block text-review-ink") if state.unknown? && state.detail.include?(Stock::Supply::DROPPED))
      ])
    end

    DISCOUNT_STATES = {
      "waiting" => [ "waiting for a run", :info ], "in_shop" => [ "in the shop", :good ], "over_in_shop" => [ "over, still in the shop", :warn ],
      "lapsed" => [ "over before a run wrote it", :neutral ], "closed" => [ "closed", :neutral ]
    }.freeze

    # The words of a state and their tone; the shop did not answer a write that is over.
    def discount_state_badge(discount, state)
      return [ "over, may still be in the shop", :warn ] if state == "over_in_shop" && discount.unanswered?

      DISCOUNT_STATES.fetch(state)
    end

    # What a discount is on that day (Discount#state), with since when.
    def discount_state_text(discount, day)
      state = discount.state(day)
      text, tone = discount_state_badge(discount, state)
      since = case state
      when "in_shop" then timestamp(discount.written_at)
      when "over_in_shop" then discount.over_from&.iso8601
      end
      safe_join([ badge(text, tone), (tag.span(safe_join([ "since", since ], " "), class: "text-xs text-muted") if since) ].compact, " ")
    end

    # An e-mail address that breaks before its "@" where a cell is narrow.
    def breakable_address(address) = safe_join(address.to_s.split(/(?=@)/), tag.wbr)

    # Until when a discount holds, or held: the day a person took it back
    # where that came first (Discount#over_from), with who did.
    def discount_until_text(discount)
      taken_back = FeedSettings.business_day(discount.ended_at) if discount.ended?
      if taken_back && taken_back == discount.over_from then safe_join([ "taken back ", tag.span(calendar_day(taken_back), class: "whitespace-nowrap"), " by ", breakable_address(discount.ended_by) ])
      elsif discount.ends_on then tag.span(calendar_day(discount.ends_on), class: "whitespace-nowrap")
      else tag.span("no last day", class: "text-muted")
      end
    end

    # Who writes a discount that is due: the scheduled run, where the owner
    # released the prices and its own check would take it now, else why it
    # does not, else a person.
    def discount_writer(prepared, discount)
      return PlainWords.write_stock unless discount && discounts_by_itself?

      refusal = Imports::Automation::PriceCheck.new.discount_refusal(prepared, discount)
      return "A scheduled run writes it by itself, usually within the hour." unless refusal
      return "A scheduled run writes it by itself, usually within the hour after the last push or check a person made of this product." if refusal.code == "person_at"

      "The scheduled run does not write it now. #{refusal.detail}"
    end

    # Whether the scheduled run writes prices now, whatever a product says.
    def discounts_by_itself? = Imports::Automation::Mode.current.writes.include?(:prices)

    # What a person confirms before a discount is ended.
    def end_discount_text(discount)
      return "End the discount? The shop no longer has this product or variant: the discount is closed here, and nothing is sent." if discount.out_of_shop?
      return "End the discount? No run wrote it: the shop has nothing of it." unless discount.written? || discount.unanswered?

      "End the discount? #{discounts_by_itself? ? 'A scheduled run, or a confirmed run of keeping the stock and prices,' : 'The next confirmed run of keeping the stock and prices'} puts the regular price back."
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

    # What giving a variant's stock back would put into the shop, from what the shop last stated.
    def give_back_text(variant)
      had = variant.had_at_take_over
      return "the app does not know what the shop had before" if had.nil?
      return "the app changed nothing, so nothing is written" if variant.as_taken_over? && !variant.stock_answer_lost?

      back = Stock::Policy.put_back(had: had, offered: variant.offered, available: variant.shop_available)
      return "the shop had #{had} at the take-over; its number now is not known yet" if back.leaves?

      # A cut without an answer is not in the ledger: its units are among the sold ones, and nobody knows whether they are.
      since = variant.stock_answer_lost? ? "sold since, or taken away by a write the shop did not answer" : "sold since"
      "the shop had #{had} at the take-over, #{back.sold} #{since}: #{back.write?(variant.shop_available) ? "#{variant.shop_available} → #{back.target}" : "#{back.target} stays"}"
    end

    # A stock write the shop did not answer: what was sent, what the app makes
    # of it and what a person can do; nil where there is none.
    def stock_answer_text(variant)
      return unless variant.stock_answer_lost?

      from, to, settled = variant.stock_sent.values_at("from", "to", "settled")
      sent = "The app sent #{from} → #{to} on #{timestamp(variant.stock_sent_at)}, and the shop did not answer."
      units = pluralize((to - from).abs, "unit")
      case settled
      when nil then "#{sent} Nothing is written until the shop's number was read again."
      when "once" then "#{sent} The app sends this only once and writes nothing more. The last reading showed #{variant.shop_available}. Check the number in Shopify and correct it there if needed."
      else
        unless variant.managed?
          return "#{sent} It is not known whether it arrived or the units were sold. The shop had #{variant.had_at_take_over} at the take-over and has #{variant.shop_available} now. " \
                 "Check the number in Shopify and correct it there if needed."
        end

        "#{sent} It is not known whether it arrived, so the app counts #{units} as sold. If you still have units of your own that are not on offer, record them as a purchase."
      end
    end

    # A variant of the supplier's listing by its name, and one a lost pair may be made with again.
    def listed_words(listed) = [ listed.name.presence || listed.variant_key, listed.scale.presence ].compact.uniq.join(" · ")
    def free_listed_words(listed) = [ listed_words(listed), listed.availability&.tr("_", " ") ].compact.join(" · ")

    # Which variants of the two listings of a proposal are left over, for a product taken in for its stock (#170).
    def left_over_words(candidate)
      left = SuccessorPairs.left_over(candidate) { |listed| listed_words(listed) }
      old, new = left.old.to_sentence.presence, left.fresh.to_sentence.presence
      sides = if old && new then "no pair for #{old} of the old listing, and none for #{new} of the new one"
      elsif old then "no pair for #{old} of the old listing"
      elsif new then "only the new listing has #{new}"
      end
      [ sides, ("#{pluralize(left.earlier, 'variant')} stayed with an earlier listing" if left.earlier.positive?) ].compact.join("; ")
    end

    # What a person reads beside a variant of the shop in the choice at a join (_successor_pairs), and the choice that leaves it where it is.
    def old_side_words(row)
      return "at an earlier listing#{": #{listed_words(row.listed)}" if row.listed}" if row.earlier

      row.listed ? "at the old listing: #{listed_words(row.listed)}" : "not paired with the old listing any more"
    end

    def stays_words(row)
      return "None of these: it stays with the earlier listing" if row.earlier

      row.listed ? "None of these: it stays with the old listing" : "None of these"
    end

    # --- StoreMate's export (docs/SHOPIFY.md, "StoreMate's export") ---

    STOREMATE_STATES = {
      "read" => [ "waits for your confirmation", :info ], "in_use" => [ "in use", :good ], "replaced" => [ "replaced", :neutral ], "discarded" => [ "discarded", :neutral ]
    }.freeze
    STOREMATE_LISTS = {
      "proposed" => "Proposed at a take-over", "kept" => "Kept by the import", "not_linked" => "Not linked yet", "no_variant" => "No variant of the shop",
      "no_units" => "No units", "unreadable" => "Not readable"
    }.freeze

    def storemate_state(upload)
      return badge(*StoremateHelper::READING_STATES.fetch(upload.state)) if upload.api?
      return badge("confirmed, not used now", :neutral) if upload.in_use? && FeedSettings.storemate_api_counts?

      badge(*STOREMATE_STATES.fetch(upload.state))
    end

    # What does not enter a variant's numbers and a person may want to know:
    # sales of the product on no variant or on another one, purchases without a unit.
    def storemate_remarks(holding)
      [
        ("#{holding.closed} linked to a cancelled or refunded sale" if holding.closed.positive?),
        ("#{pluralize(holding.sold_without_variant, 'unit')} of this product sold without a variant" if holding.sold_without_variant.positive?),
        ("#{pluralize(holding.sold_elsewhere, 'unit')} of this product sold on variants without a purchase here" if holding.sold_elsewhere.positive?),
        ("#{pluralize(holding.without_units, 'purchase')} without a unit" if holding.without_units.positive?),
        ("matched by SKU" if holding.by_sku),
        (StoremateHelper::DOUBTS_IN_SHORT.fetch(holding.doubt) if holding.doubt)
      ].compact
    end

    # What an upload cannot know, in sentences: the sales since it was made,
    # and the rows that did not read, which may name any variant or SKU.
    def storemate_limits(upload)
      return storemate_reading_limits(upload) if upload.api?

      since = "#{upload.old? ? 'Its figures are more than a day old: sales' : 'Sales'} since #{calendar_day(FeedSettings.business_day(upload.as_of))} are not in it."
      unreadable = "#{pluralize(number_with_delimiter(upload.unreadable_count), 'row')} could not be read and may name this variant or its SKU." if upload.unreadable_count.positive?
      [ since, unreadable ].compact.join(" ")
    end

    # At "Take the stock over": where the proposed number comes from, and
    # what the export cannot know. export: the Holdings of the upload in use;
    # holding: what they say about the variant, nil where no purchase names it;
    # variant: the shop's.
    def take_over_export_text(holding, export, variant)
      return storemate_reading_text(holding, export, variant) if export.upload.api?

      "StoreMate's export of #{calendar_day(export.upload.day)}: #{take_over_export_result(holding, export)}. #{storemate_limits(export.upload)}"
    end

    def take_over_export_result(holding, export)
      return "a warehouse of the export has no decision yet, so nothing is proposed" unless export.decided?
      return "the export names no purchase of this variant" if holding.nil?
      return "#{pluralize(holding.without_units, 'purchase')} of this variant, none with a unit in StoreMate: nothing is proposed" if holding.units.zero?

      left_out = holding.left_out.values.sum
      units = "#{pluralize(holding.units, 'unit')}, #{holding.free} free (#{holding.linked} with a sale, #{left_out} left out)"
      sales = holding.unlinked_sales.nil? ? "sales not linked yet are not known" : "#{holding.unlinked_sales} sold and not linked yet"
      result = [ "#{holding.proposal} proposed", ("#{holding.owed} owed" if holding.owed.positive?) ].compact.join(", ")
      apart = ("; #{pluralize(holding.without_units, 'purchase')} without a unit not counted" if holding.without_units.positive?)
      matched = "; matched by its SKU, not by the shop's number" if holding.by_sku
      "#{units}, #{sales}: #{result}#{apart}#{matched}"
    end

    # Sales the export cannot tell the variant of: never subtracted by the import (#107, FD).
    def take_over_export_warning(holding)
      sold = holding&.sold_without_variant.to_i
      # A reading of the API proposes nothing then and has said why.
      return unless sold.positive? && holding.doubt.nil?

      "#{pluralize(sold, 'unit')} of this product #{sold == 1 ? 'is' : 'are'} sold without a variant in StoreMate: #{sold == 1 ? 'it may be one' : 'they may be some'} of these."
    end

    # Why a row was left out, in words; an unforeseen error by its class.
    def storemate_unreadable_text(entry)
      [ Stock::Storemate::Export::REASONS.fetch(entry["reason"], entry["reason"]), entry["error"] ].compact.join(": ")
    end
  end
end
