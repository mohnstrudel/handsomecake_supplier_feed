module Admin
  # The words of the dashboard (docs/design/README.md, "The dashboard"): the
  # rows of "Waits for a person", what happens next to a stock the supplier
  # no longer covers, and what the tile "Automation" says of the scheduled
  # run; and the entries and the mode pill of Shop import's status bar. The
  # readers say what is the case (Admin::StatusLine, Admin::AutomationNumbers,
  # Imports::Automation::Mode, Admin::CatalogNumbers, Admin::ShopNumbers);
  # how it is worded is decided here, once.
  module DashboardHelper
    # A row of "Waits for a person": a number above 0, the list that shows
    # exactly that number, and the reason's name in Admin::AttentionNames.
    AttentionRow = Data.define(:reason, :label, :number, :path)
    # What the tile "Automation" says of one thing that happens by itself:
    # parts, what came of it, each a FeedPart in words with its tone (:good,
    # :warn, :bad or nil); verdict, what the tile's first line says of it
    # where it is not up to date (#overall_verdict); path, the run it is read from.
    FeedPart = Data.define(:words, :tone)
    Feed = Data.define(:name, :at, :parts, :verdict, :path) do
      def words = parts.map(&:words).join(", ")
      # The worst of its parts': nothing is good beside something that is not.
      def tone = %i[bad warn good].detect { |tone| parts.any? { |part| part.tone == tone } }
    end

    # What each count of a scheduled run (ImportRun::COUNTS) says beside the
    # time of the run: its kind, and the thing counted, for one and for more;
    # counts that say the same are added up.
    # done: it did that; wrong: it went wrong, in red; held: something stood
    # in the way, waits: it is left for a later run, left: a person or another
    # process had it, all three in amber; silent: work behind another count,
    # which says nothing went wrong and nothing waits. A new count of
    # ImportRun needs its line here: a spec compares the two.
    RUN_COUNTS = {
      "listings_new" => [ :done, "prepared", "prepared" ],
      "products_again" => [ :done, "prepared", "prepared" ],
      "dry_runs_create" => [ :done, "dry run", "dry runs" ],
      "dry_runs_complete" => [ :done, "dry run", "dry runs" ],
      "dry_runs_nothing" => [ :done, "dry run", "dry runs" ],
      "drafts_created" => [ :done, "draft created", "drafts created" ],
      "activations_done" => [ :done, "activated", "activated" ],
      "activations_nothing" => [ :done, "active already", "active already" ],
      "stock_written" => [ :done, "stock write", "stock writes" ],
      "stock_nothing" => [ :done, "stock check without a change", "stock checks without a change" ],
      "prices_written" => [ :done, "price write", "price writes" ],
      "prices_nothing" => [ :done, "price check without a change", "price checks without a change" ],
      "places_written" => [ :done, "set to \"Released in China\"", "set to \"Released in China\"" ],
      "products_failed" => [ :wrong, "product not prepared because of an error", "products not prepared because of an error" ],
      "drafts_failed" => [ :wrong, "draft failed", "drafts failed" ],
      "drafts_incomplete" => [ :wrong, "draft incomplete", "drafts incomplete" ],
      "stock_failed" => [ :wrong, "stock write failed", "stock writes failed" ],
      "stock_incomplete" => [ :wrong, "stock write did not end as planned", "stock writes did not end as planned" ],
      "prices_failed" => [ :wrong, "price write failed", "price writes failed" ],
      "prices_incomplete" => [ :wrong, "price write did not end as planned", "price writes did not end as planned" ],
      "places_failed" => [ :wrong, "warehouse location not written", "warehouse locations not written" ],
      "activations_failed" => [ :wrong, "activation failed", "activations failed" ],
      "activations_incomplete" => [ :wrong, "activation did not end as planned", "activations did not end as planned" ],
      "dry_runs_blocked" => [ :held, "dry run", "dry runs" ],
      "drafts_blocked" => [ :held, "draft", "drafts" ],
      "stock_blocked" => [ :held, "stock write", "stock writes" ],
      "prices_blocked" => [ :held, "price write", "price writes" ],
      "activations_blocked" => [ :held, "activation", "activations" ],
      "listings_waiting" => [ :waits, "new listing", "new listings" ],
      "products_waiting" => [ :waits, "product to prepare again", "products to prepare again" ],
      "dry_runs_waiting" => [ :waits, "dry run", "dry runs" ],
      "drafts_waiting" => [ :waits, "draft", "drafts" ],
      "drafts_spaced" => [ :waits, "side product until its turn", "side products until their turn" ],
      "stock_waiting" => [ :waits, "stock", "stocks" ],
      "prices_waiting" => [ :waits, "price", "prices" ],
      "places_waiting" => [ :waits, "warehouse location", "warehouse locations" ],
      "activations_waiting" => [ :waits, "activation", "activations" ],
      "products_left" => [ :left, "product to prepare", "products to prepare" ],
      "dry_runs_left" => [ :left, "dry run", "dry runs" ],
      "drafts_left" => [ :left, "draft", "drafts" ],
      "stock_left" => [ :left, "stock", "stocks" ],
      "prices_left" => [ :left, "price", "prices" ],
      "activations_left" => [ :left, "activation", "activations" ],
      "steps_run" => [ :silent ], "ai_requests" => [ :silent ], "listings_read" => [ :silent ], "places_read" => [ :silent ]
    }.freeze
    FEED_TONES = { good: "dash-ok", warn: "dash-review", bad: "dash-warn", nil => "text-muted" }.freeze
    # How the counts of a kind that is no doing are put together.
    RUN_KINDS = { held: "Blocked", waits: "Waiting", left: "Left for now" }.freeze

    # The limits of the day (Admin::AutomationNumbers) and the part of the
    # page of the scheduled runs that says how each is counted.
    LIMIT_NAMES = { drafts: "Drafts", activations: "Activations", stock: "Stock writes", prices: "Price writes" }.freeze
    LIMIT_SECTIONS = { drafts: "stage-two", activations: "stage-three", stock: "scheduled-stock", prices: "scheduled-prices" }.freeze
    # How long a name in "Waits for a person" may be before it is cut.
    NAME = 32
    AT_THE_SUPPLIER = { sold_out: "Sold out", closed: "Listing closed" }.freeze

    # How the latest synchronisation ended where it did not end well.
    SYNC_FAILURES = { "failed" => "latest run failed", "blocked" => "supplier refused", "interrupted" => "latest run interrupted" }.freeze

    NOT_A_PERSON = "A person's confirmed push is not meant.".freeze

    # What every page says of a limit of 0: there is no budget, which is not
    # a budget that is used up.
    NO_BUDGET = "no budget".freeze

    # The business day under the title (owner, decision J): the day the shop
    # counts, in its own zone. No local-time controller: a viewer's browser
    # must not shift it. It reads as the times on the page do
    # (UiHelper#calendar_day).
    def business_day_note(now = Time.current)
      date = FeedSettings.business_day(now)
      tag.span(safe_join([ "Business day ", tag.time(calendar_day(date), datetime: date.iso8601) ]), title: "Counted in #{FeedSettings.business_time_zone.tzinfo.name}")
    end

    # The model cost of today for the strip: two decimals, and an amount too
    # small for them is said to be one, not 0.00.
    def cost_figure(cost)
      cost.positive? && cost < BigDecimal("0.01") ? "<0.01" : Ai::Cost.format(cost, 2)
    end

    # One entry of the status line: :sync, :run or :shop with its
    # Admin::StatusLine::Entry. Every state is a word; the tone of a badge
    # only supports it.
    def status_entry(name, entry)
      case name
      when :sync then sync_entry(entry)
      when :run then run_entry(entry)
      when :shop then shop_entry(entry)
      else raise ArgumentError, "No entry of the status line is named #{name.inspect}."
      end
    end

    # What the scheduled run may write now (owner, decisions H and M), as a
    # badge that leads to the runs. It speaks of the scheduled run only, and
    # it names IMPORT_AUTOMATION_SHOP as a key, never its value.
    def mode_pill(mode)
      text, tone = mode_words(mode)
      link_to admin_import_runs_path, title: mode_title(mode), class: "rounded-lg" do
        tag.span(text, class: "badge #{UiHelper::TONES.fetch(tone)}")
      end
    end

    # The rows of "Waits for a person" (owner, decision Q), in their order, a
    # row with 0 left out. Each number has one reader and links to the list
    # that shows it; the address is made from the parameters the names beside
    # it are read with (Admin::AttentionNames::LISTS).
    def attention_rows(catalog, shop)
      [
        [ :failed, "Failed preparations", shop.failed ],
        [ :review, "Shop import reviews", shop.review ],
        [ :side_waited_out, "Side products that waited #{Imports::Automation::Spacing::WAIT_LIMIT.in_days.to_i} days", shop.side_waited_out ],
        [ :successors_proposed, "Successor listings to decide", shop.successors_proposed ],
        [ :franchises_to_confirm, "Franchises to confirm", shop.franchises_to_confirm ],
        [ :franchises_not_sorted, "Franchises not sorted", sorting_in_use?(shop) ? shop.franchises_not_sorted : 0 ],
        [ :gone, "No longer in the shop", shop.gone ],
        [ :something_open, "In the shop, something open", shop.something_open ],
        [ :needs_review, "Manual supplier checks", catalog.needs_review ],
        [ :unknown_price, "Missing full price", catalog.unknown_price ],
        [ :missing_images, "Missing images", catalog.missing_images ],
        [ :details_failed, "Details not read", catalog.failed ]
      ].filter_map { |reason, label, number| AttentionRow.new(reason: reason, label: label, number: number, path: attention_path(reason)) if number.positive? }
    end

    # A name beside a reason: a product by its character, else its title,
    # else its key, or a franchise; without the supplier's mark in front
    # ("【PRE-ORDER】") and cut where it is long (the link's title has all of
    # it), and a link to its page.
    def attention_name(record)
      name, path = case record
      when Franchise then [ record.name, admin_franchises_path(anchor: "franchise-#{record.id}") ]
      when Product then [ record.title, admin_product_path(record) ]
      else [ prepared_name(record), prepared_product_path(record) ]
      end
      short = name.to_s.sub(/\A【[^】]*】\s*/, "").presence.to_s.truncate(NAME, separator: " ")
      path ? link_to(short, path, title: (name if short != name), class: "names-link") : short
    end

    def prepared_name(prepared) = prepared.character.presence || prepared.title.presence || prepared.import_key

    # What the supplier says of a product still on offer
    # (Imports::Automation::MaintenanceCheck#to_zero), in words.
    def at_the_supplier(entry) = AT_THE_SUPPLIER.values_at(*entry.kinds).join(", ").capitalize

    # What happens to its stock next: the reason it waits, in the check's own
    # words; else what the scheduled run does, and when, as the order and the
    # limits it takes say (MaintenanceCheck#to_zero_turn); or, where that
    # writes no stock, what a person presses.
    def next_for_stock(check, prepared, entry, mode, numbers)
      refusal = check.to_zero_refusal(prepared, entry)
      return refusal.detail if refusal
      return "Press #{PlainWords::READ_STOCK} on its page." unless mode.writes.include?(:stock)
      return "Too many stock writes of today were left in doubt: the scheduled run goes on tomorrow." if numbers.stock_ended?

      case check.to_zero_turn(prepared, entry)
      when :next then "The next scheduled run sets it to 0."
      when :tomorrow then "Today's limit of stock writes is used up. A scheduled run sets it to 0 from tomorrow on."
      else "A coming scheduled run sets it to 0 (at most #{pluralize(FeedSettings.import_automation_stock_per_run, "product")} a run)."
      end
    end

    # Main or side (#121): whether "Franchises not sorted" says anything.
    # While no franchise is sorted as main the scheduled run keeps no
    # distance between side products, and the number would mean nothing:
    # the card says that in a sentence (#sorting_idle?).
    def sorting_in_use?(shop) = shop.main_franchise?

    # No franchise is main, though there are franchises: the sentence of
    # "Waits for a person" that stands in for the number. It stays until one is
    # main, also where every franchise is sorted as side, or only proposed
    # ones are left (their "Confirm" sorts them): no distance is kept then.
    def sorting_idle?(shop) = !shop.main_franchise? && shop.franchises?

    # Where a budget stands, decided once for the dashboard's card and Shop
    # import's line: :none for a limit of 0, :used_up from the limit on,
    # :open below it.
    def budget_state(spent, limit)
      raise ArgumentError, "Money is a BigDecimal, never a Float." if [ spent, limit ].any?(Float)
      return :none unless limit.to_d.positive?

      # A sum over no row is the Integer 0.
      spent.to_d >= limit.to_d ? :used_up : :open
    end

    # The budget that stops model work, in a sentence for Shop import, or nil
    # where both have room: the day's before the month's. A limit of 0 reads
    # as on the dashboard (NO_BUDGET), never as a budget of 0.00 USD that is
    # used up.
    def budget_stop(summary)
      name, state, budget = budget_stopping(summary)
      case state
      when :none then "Model work has #{NO_BUDGET}: the #{name} model budget is 0."
      when :used_up then "The #{name} model budget is used up (#{usd(budget[:limit], 2)})."
      end
    end

    # The budget that stops model work, as [name, state, budget], or nil:
    # the one budget_stop words, for the tone of Shop import's line.
    def budget_stopping(summary)
      [ [ "daily", summary[:day] ], [ "monthly", summary[:month] ] ].each do |name, budget|
        state = budget_state(budget[:spent], budget[:limit])
        return [ name, state, budget ] unless state == :open
      end
      nil
    end

    # What is spent of a budget, for the amount, the bar and its label.
    # { day: …, month: … } of Ai::Budget#summary gives one each.
    def budget_meter(spent, limit)
      none = budget_state(spent, limit) == :none
      spent, limit = spent.to_d, limit.to_d
      {
        left: [ limit - spent, 0 ].max, used_up: spent >= limit, none: none,
        # A <progress> needs a max above 0: without a budget the bar is full.
        max: (none ? BigDecimal("1") : limit).to_s("F"), value: (none ? BigDecimal("1") : [ spent, limit ].min).to_s("F")
      }
    end

    # What the scheduled run may write now, as the first sentence of the tile
    # "Automation". Imports::Automation::Mode says what holds; the pill of
    # Shop import words the same in short (#mode_pill). It names
    # IMPORT_AUTOMATION_SHOP as a key, never its value.
    def mode_sentence(mode)
      return safe_join([ "The scheduled run is ", tag.strong("off"), ": it prepares nothing and writes nothing." ]) if mode.off?
      return safe_join([ "The scheduled run ", tag.strong("prepares and makes dry runs"), ". It writes nothing to the shop." ]) if mode.released.empty?
      return safe_join([ "The scheduled run ", tag.strong("writes nothing to the shop"), " now." ]) if mode.held

      safe_join([ "The scheduled run ", to_sentence(written_words(mode.writes).map { |words| tag.strong(words) }), "." ])
    end

    # Why the scheduled run does not write what was released, or what is
    # wrong with its setting, in a sentence; nil where nothing is.
    def mode_note(mode)
      return "IMPORT_AUTOMATION is \"#{mode.unknown}\", which is no stage of this version." if mode.unknown
      return if mode.off? || mode.released.empty?

      case mode.held
      when :shop_not_named then "IMPORT_AUTOMATION_SHOP does not name the shop, so nothing is written."
      when :stopped then "Stopped by an administrator. Release the stop on the page of the scheduled runs."
      end
    end

    # The rungs of the ladder: [ name, :below, :now or :above ]. A stage names
    # what it includes, and each includes the ones below it on the ladder.
    def stage_ladder(stage)
      now = RunsHelper::STAGE_NAMES.keys.index(stage)
      RunsHelper::STAGE_NAMES.values.each_with_index.map { |name, index| [ name, index == now ? :now : (index < now ? :below : :above) ] }
    end

    # What happens by itself, when it last did, and what it came to: the
    # three entries of Admin::StatusLine as rows of a table.
    def feeds(status) = [ sync_feed(status.sync), run_feed(status.run), shop_feed(status.shop) ]

    # A part in its tone, with the icon that supports the words: the check
    # only for what is good, the triangle for what went wrong or waits.
    def feed_part(part)
      symbol = { good: "check", warn: "triangle-exclamation-point", bad: "triangle-exclamation-point" }[part.tone]
      tag.span(safe_join([ (icon(symbol) if symbol), tag.span(part.words) ].compact), class: "dash-result #{FEED_TONES.fetch(part.tone)}")
    end

    # The first line of the tile, in one sentence with its tone: that all
    # three are up to date, or which are not and why. What a run left waiting
    # is said beside the run and takes nothing from this line: the run did
    # its work. With the scheduled run off, or no shop connected, that part
    # is no news.
    def overall_verdict(feeds)
      behind = feeds.select(&:verdict)
      return FeedPart.new(words: "Everything up to date.", tone: :good) if behind.empty?

      FeedPart.new(words: "#{behind.map(&:verdict).to_sentence.upcase_first}.", tone: behind.any? { |feed| feed.tone == :bad } ? :bad : :warn)
    end

    # Where the page of the scheduled runs says how a limit is counted, or
    # nil while that page has no such part (ImportRunsController#index).
    def limit_path(limit, mode)
      shown = case limit.kind
      when :drafts then !mode.off?
      when :activations then FeedSettings.import_automation_creates_drafts?
      when :stock, :prices then !mode.off? || FeedSettings.import_automation_stock?
      end
      admin_import_runs_path(anchor: LIMIT_SECTIONS.fetch(limit.kind)) if shown
    end

    # Why a limit is not in use: the stage in force does not write this, or
    # the switch of the stock or the prices is off.
    def limit_unused(limit)
      return if limit.released?

      on = { stock: FeedSettings.import_automation_stock?, prices: FeedSettings.import_automation_prices? && FeedSettings.import_automation_stock? }
      on.fetch(limit.kind, true) ? "not at this stage" : "switched off"
    end

    private

    def attention_path(reason)
      list, params = AttentionNames::LISTS.fetch(reason)
      { imports: :admin_imports_path, products: :admin_products_path, franchises: :admin_franchises_path }.fetch(list).then { |path| public_send(path, **params) }
    end

    def sync_feed(entry)
      path = admin_sync_run_path(entry.run) if entry.run
      words, tone, verdict = case entry.state
      when "unknown" then [ "never read", :warn, "the supplier's listings were never read" ]
      # The time beside it is the last that ended well.
      when "failed"
        refused = entry.run.status == "blocked"
        [ refused ? "latest run: supplier refused" : SYNC_FAILURES.fetch(entry.run.status), :bad,
          refused ? "the supplier refused the latest synchronisation" : "the latest synchronisation #{entry.run.status == "failed" ? "failed" : "was interrupted"}" ]
      when "partial" then [ "partly successful", :warn, "the latest synchronisation was only partly successful" ]
      when "stale" then [ "out of date", :warn, "the supplier's listings are out of date" ]
      else [ "read, #{number_with_delimiter(entry.run&.products_created.to_i)} new", :good ]
      end
      Feed.new(name: "Supplier listings", at: entry.at, parts: [ FeedPart.new(words: words, tone: tone) ], verdict: verdict, path: path)
    end

    def run_feed(entry)
      parts = entry.run ? run_parts(entry.run) : [ FeedPart.new(words: entry.state == "unknown" ? "no run recorded yet" : "no run recorded", tone: :warn) ]
      parts.unshift(FeedPart.new(words: "out of date", tone: :warn)) if entry.state == "stale"
      parts = [ FeedPart.new(words: "nothing was due", tone: :good) ] if parts.empty?
      # The stage is off: what the last run came to is told, and is no alarm.
      parts = parts.map { |part| part.with(tone: nil) } if entry.state == "off"
      Feed.new(name: "Scheduled run", at: entry.at, parts: parts, verdict: (run_verdict(entry, parts) unless entry.state == "off"), path: (admin_import_runs_path if entry.run))
    end

    def run_verdict(entry, parts)
      case entry.state
      when "unknown" then "the scheduled run never ran"
      when "failed" then entry.run.interrupted? ? "the last scheduled run was interrupted" : "the last scheduled run #{entry.run.blocked? ? "was blocked" : "failed"}"
      when "stale" then "the scheduled run is out of date"
      else
        if parts.any? { |part| part.tone == :bad } then "something went wrong in the last scheduled run"
        elsif entry.run.time_box? then "the last scheduled run ran out of time"
        end
      end
    end

    def shop_feed(entry)
      words, tone, verdict = case entry.state
      when "off" then [ "shop not connected", nil ]
      when "unknown" then [ "never read", :warn, "the shop's stock was never read" ]
      when "stale" then [ "out of date", :warn, "the shop's stock is out of date" ]
      else [ "read", :good ]
      end
      Feed.new(name: "Shop's stock", at: (entry.at unless entry.state == "off"), parts: [ FeedPart.new(words: words, tone: tone) ], verdict: verdict, path: nil)
    end

    # What came of a scheduled run: how it ended where it did not end well,
    # what went wrong, what waits, and what it did, from its own counts
    # (RUN_COUNTS). What it did is good only where nothing stands beside it.
    def run_parts(run)
      counted = RUN_COUNTS.keys.group_by { |name| RUN_COUNTS.fetch(name) }.transform_values { |names| names.sum { |name| run.number(name) } }
      said = lambda do |kind|
        counted.filter_map { |(of, one, many), number| "#{number_with_delimiter(number)} #{number == 1 ? one : many}" if of == kind && number.positive? }.join(", ").presence
      end

      parts = [
        [ (run.status if StatusLine::FAILED_RUNS.include?(run.status)), :bad ],
        [ said.(:wrong), :bad ],
        [ ("ran out of time" if run.time_box?), :warn ],
        *RUN_KINDS.map { |kind, words| [ said.(kind)&.prepend("#{words}: "), :warn ] },
        [ ("running now" if run.running?), nil ]
      ].select(&:first)
      parts << [ said.(:done), (:good if parts.empty?) ] if said.(:done)
      parts.map { |words, tone| FeedPart.new(words: words, tone: tone) }
    end

    # What the run writes now, as verbs. A kind of write added to
    # Writer::RELEASES later is named by its key until it is worded here.
    def written_words(writes)
      drafts = if writes.include?(:draft) && writes.include?(:activation) then "creates and activates drafts"
      elsif writes.include?(:draft) then "creates drafts"
      elsif writes.include?(:activation) then "activates drafts"
      else "makes dry runs"
      end
      others = (writes - %i[draft activation stock prices]).map { |kind| "writes: #{kind.to_s.humanize(capitalize: false)}" }
      [ drafts, ("keeps the stock" if writes.include?(:stock)), ("writes prices and discounts" if writes.include?(:prices)), *others ].compact
    end

    def sync_entry(entry)
      return "Last sync: never" if entry.state == "unknown"

      words = [ safe_join([ "Last sync ", timestamp(entry.at) ]) ]
      case entry.state
      when "partial" then words << link_to(badge("partly successful", :warn), admin_sync_run_path(entry.run), class: "rounded-lg")
      when "failed" then words << link_to(badge(SYNC_FAILURES.fetch(entry.run.status), :bad), admin_sync_run_path(entry.run), class: "rounded-lg")
      when "stale" then words << badge("out of date", :warn)
      end
      safe_join(words, " ")
    end

    # The entry tells the run only. That the scheduled run is off is the mode
    # pill's to say, beside it: said here too, the line would say it twice.
    def run_entry(entry)
      return "No scheduled run recorded yet" if entry.state == "unknown"
      return "No run recorded" if entry.at.nil?

      words = [ link_to(safe_join([ "Last run ", timestamp(entry.at) ]), admin_import_runs_path, class: "rounded hover:underline") ]
      case entry.state
      when "partial" then words << badge("partly done", :warn)
      when "failed" then words << badge(entry.run.status, :bad)
      when "stale" then words << badge("out of date", :warn)
      end
      safe_join(words, " ")
    end

    def shop_entry(entry)
      return "Shop not connected" if entry.state == "off"
      return "Shop stock: never read" if entry.state == "unknown"

      words = [ safe_join([ "Shop stock read ", timestamp(entry.at) ]) ]
      words << badge("out of date", :warn) if entry.state == "stale"
      safe_join(words, " ")
    end

    # The table of docs/design/README.md, "The mode pill". "Preview only"
    # stands only where the scheduled run writes nothing and nothing is
    # released.
    def mode_words(mode)
      return [ "Scheduled run off", :neutral ] if mode.off?
      return [ "Preview only · No Shopify writes", :info ] if mode.released.empty?
      return [ "No Shopify writes · IMPORT_AUTOMATION_SHOP does not name the shop", :warn ] if mode.held == :shop_not_named
      return [ "No Shopify writes · stopped by an administrator", :warn ] if mode.held

      [ written(mode.writes), :accent ]
    end

    def written(writes)
      drafts = if writes.include?(:draft) && writes.include?(:activation) then "Creates and activates drafts"
      elsif writes.include?(:draft) then "Creates drafts"
      elsif writes.include?(:activation) then "Activates drafts"
      else "Dry runs"
      end
      # A kind of write added to Writer::RELEASES later is named by its key until it is worded here.
      others = (writes - %i[draft activation stock prices]).map { |kind| "Writes: #{kind.to_s.humanize(capitalize: false)}" }
      [ drafts, ("Keeps the stock" if writes.include?(:stock)), ("Writes prices and discounts" if writes.include?(:prices)), *others ].compact.join(" · ")
    end

    def mode_title(mode)
      stage = if mode.unknown then "IMPORT_AUTOMATION is \"#{mode.unknown}\", which is no stage of this version: the scheduled run is off."
      else "The stage of the scheduled run is #{mode.stage} (IMPORT_AUTOMATION)#{', and it keeps the stock (IMPORT_AUTOMATION_STOCK)' if mode.released.include?(:stock)}#{' and writes the prices (IMPORT_AUTOMATION_PRICES)' if mode.released.include?(:prices)}."
      end
      "#{stage} #{NOT_A_PERSON}"
    end
  end
end
