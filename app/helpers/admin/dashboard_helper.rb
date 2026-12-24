module Admin
  # The words of the dashboard (docs/design/README.md, "The dashboard"): the
  # date pill, the status line with the mode pill, and the rows of "Needs
  # attention". The readers say what is the case (Admin::StatusLine,
  # Imports::Automation::Mode, Admin::CatalogNumbers, Admin::ShopNumbers);
  # how it is worded is decided here, once.
  module DashboardHelper
    # A row of "Needs attention": a number above 0 and the list that shows
    # exactly that number.
    AttentionRow = Data.define(:label, :number, :path, :icon, :tone)

    # The tile of a row by its tone (app/assets/tailwind/components/base.css).
    ICON_TILES = {
      good: "icon-tile-success", warn: "icon-tile-review", bad: "icon-tile-error", info: "icon-tile-info", ai: "icon-tile-ai",
      accent: "icon-tile-accent", neutral: "icon-tile-neutral"
    }.freeze

    # What the status line's dot says, in words: the dot itself is decoration.
    STATUS_WORDS = { good: "Everything up to date", warn: "Something needs a look", bad: "Something failed" }.freeze
    STATUS_DOTS = { good: "status-dot-good", warn: "status-dot-warn", bad: "status-dot-bad" }.freeze

    # How the latest synchronisation ended where it did not end well.
    SYNC_FAILURES = { "failed" => "latest run failed", "blocked" => "supplier refused", "interrupted" => "latest run interrupted" }.freeze

    NOT_A_PERSON = "A person's confirmed push is not meant.".freeze

    # What every page says of a limit of 0: there is no budget, which is not
    # a budget that is used up.
    NO_BUDGET = "no budget".freeze

    # The business day beside the title (owner, decision J): the day the shop
    # counts, in its own zone. No local-time controller: a viewer's browser
    # must not shift it. It reads as the times beside it do
    # (UiHelper#calendar_day).
    def business_day_pill(now = Time.current)
      date = FeedSettings.business_day(now)
      tag.span(class: "pill", title: "Business day (#{FeedSettings.business_time_zone.tzinfo.name})") do
        safe_join([ icon("calendar"), tag.time(calendar_day(date), datetime: date.iso8601) ])
      end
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

    # :bad where an entry failed, :warn where one is partly done, out of date
    # or unknown, :good otherwise. An entry that is off is no problem.
    def status_tone(entries)
      states = entries.map(&:state)
      return :bad if states.include?("failed")

      states.intersect?(%w[partial stale unknown]) ? :warn : :good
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

    # The rows of "Needs attention" (owner, decision Q), in their order, a row
    # with 0 left out. Each number has one reader and links to the list that
    # shows it.
    def attention_rows(catalog, shop)
      [
        [ "Failed preparations", shop.failed, admin_imports_path(state: "failed"), "triangle-exclamation-point", :bad ],
        [ "Shop import reviews", shop.review, admin_imports_path(state: "review"), "search", :warn ],
        [ "Side products that waited #{Imports::Automation::Spacing::WAIT_LIMIT.in_days.to_i} days", shop.side_waited_out, admin_imports_path(draft: Imports::Automation::DraftCheck::WAITED_OUT), "calendar", :warn ],
        [ "Successor listings to decide", shop.successors_proposed, admin_imports_path(successor: "proposed"), "git-merge", :accent ],
        [ "Franchises to confirm", shop.franchises_to_confirm, admin_franchises_path, "store", :info ],
        [ "Franchises not sorted", sorting_in_use?(shop) ? shop.franchises_not_sorted : 0, admin_franchises_path(anchor: "sorting"), "sliders-horizontal", :info ],
        [ "In the shop, something open", shop.something_open, admin_imports_path(shop: "open"), "shopping-bag", :warn ],
        [ "Manual supplier checks", catalog.needs_review, admin_products_path(flag: "needs_review"), "flag", :warn ],
        [ "Missing full price", catalog.unknown_price, admin_products_path(flag: "unknown_price"), "tag", :accent ],
        [ "Missing images", catalog.missing_images, admin_products_path(flag: "missing_images"), "image", :neutral ],
        [ "Details not read", catalog.failed, admin_products_path(status: "failed"), "file-x", :bad ]
      ].filter_map { |label, number, path, icon, tone| AttentionRow.new(label:, number:, path:, icon:, tone:) if number.positive? }
    end

    # Main or side (#121): whether "Franchises not sorted" says anything.
    # While no franchise is sorted as main the scheduled run keeps no
    # distance between side products, and the number would mean nothing:
    # the card says that in a sentence (#sorting_idle?).
    def sorting_in_use?(shop) = shop.main_franchise?

    # No franchise is main, though there are franchises: the sentence of
    # "Needs attention" that stands in for the number. It stays until one is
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

    private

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
      others = (writes - %i[draft activation stock]).map { |kind| "Writes: #{kind.to_s.humanize(capitalize: false)}" }
      [ drafts, ("Keeps the stock" if writes.include?(:stock)), *others ].compact.join(" · ")
    end

    def mode_title(mode)
      stage = if mode.unknown then "IMPORT_AUTOMATION is \"#{mode.unknown}\", which is no stage of this version: the scheduled run is off."
      else "The stage of the scheduled run is #{mode.stage} (IMPORT_AUTOMATION)#{', and it keeps the stock (IMPORT_AUTOMATION_STOCK)' if mode.released.include?(:stock)}."
      end
      "#{stage} #{NOT_A_PERSON}"
    end
  end
end
