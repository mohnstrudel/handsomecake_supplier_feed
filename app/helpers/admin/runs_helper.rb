module Admin
  # The words of the page "Scheduled runs": the stages of the scheduled run,
  # what it does now, and what a run counted (ImportRun). The page's numbers
  # are the readers' (Imports::Automation); nothing is counted here.
  module RunsHelper
    # The stages as the ladder names them, in its order.
    STAGE_NAMES = { "off" => "Off", "dry_run" => "Dry runs", "drafts" => "Drafts", "activate" => "Activate" }.freeze

    # What the run does in a stage that writes nothing to the shop.
    TRIES = "Every hour the run prepares products and tries out what a push to the shop would do.".freeze

    # What the run does in a stage.
    STAGE_DOES = {
      "off" => "The scheduled run is off: it does nothing.",
      "dry_run" => "#{TRIES} It creates nothing in the shop.",
      "drafts" => "Every hour the run prepares products, tries out what a push would do, and creates new products in the shop as drafts. Customers do not see a draft.",
      "activate" => "Every hour the run prepares products, creates new ones in the shop as drafts, and activates its own drafts once they have waited. From then on customers see them."
    }.freeze

    # What the preparation may cost, in every stage but off.
    COSTS = "Preparing uses AI where that is switched on, which costs money.".freeze

    # The stock has a switch of its own (IMPORT_AUTOMATION_STOCK).
    STOCK_DOES = "It also keeps the stock in the shop right by itself, for the products whose stock the import keeps.".freeze

    # And so have the prices (IMPORT_AUTOMATION_PRICES), which need the stock's.
    PRICES_DO = "It starts and ends your discounts by itself, and raises the prices that rose and writes the costs of products the import created.".freeze

    # What holds back the writes an owner released (Imports::Automation::Mode#held).
    HELD = {
      shop_not_named: "At the moment it writes nothing to the shop: no shop is released for its writes.",
      stopped: "At the moment it writes nothing to the shop: an administrator stopped it."
    }.freeze

    # What the run would write by each release (Imports::Automation::Writer::RELEASES) if nothing held it back.
    WOULD = {
      draft: "create new products as drafts", stock: "keep the stock of the products whose stock the import keeps",
      prices: "write your discounts, the prices that rose and the costs",
      activation: "activate its own drafts once they have waited, so that customers see them"
    }.freeze

    # Why a run asked no model, or none any more (ImportRun#ai_stop), and why
    # it made no dry run, or none any more (#shop_stop): in the table's cell.
    STOP_WORDS = {
      "ai_disabled" => "AI switched off", "ai_not_configured" => "AI has no key", "ai_budget" => "AI budget used up",
      "ai_account" => "AI provider refused the key or has no credit", "ai_price_unknown" => "AI price not known",
      "shop_not_configured" => "Shopify not connected", "shop_refused" => "the shop refused access", "shop_throttled" => "the shop was too busy",
      "shop_unreadable" => "the shop's answer was not usable", "seal_failed" => "Seal could not be asked"
    }.freeze

    def stage_name(stage) = STAGE_NAMES.fetch(stage)
    def stop_words(code) = STOP_WORDS.fetch(code, code)

    # The sentences of the tile "What the run does". Where something holds its
    # writes back they say so first, and what it would write after it: the
    # tile never says that the run writes what it does not write now.
    def run_does(mode)
      return [ STAGE_DOES.fetch(mode.stage) ] if mode.off?
      return [ TRIES, COSTS, HELD.fetch(mode.held), "Otherwise it would #{mode.released.map { |kind| WOULD.fetch(kind) }.to_sentence}." ] if mode.held && mode.released.any?

      [ STAGE_DOES.fetch(mode.stage), COSTS, (STOCK_DOES if mode.released.include?(:stock)), (PRICES_DO if mode.released.include?(:prices)) ].compact
    end

    # What a run counted, one count after the other with a dot between two:
    # ink where something was counted, the colour of an error for a failure,
    # quiet at 0. items: [ [ the number, its words, :bad for a failure ], … ];
    # the words hold the number, so that a sentence reads as it is written.
    def run_counts(items)
      spans = items.map.with_index do |(number, words, tone), index|
        css = if number.zero? then nil
        else tone == :bad ? "count-bad" : "count-some"
        end
        tag.span(safe_join([ tag.span(words, class: css), (" ·" unless index == items.size - 1) ].compact), class: "whitespace-nowrap")
      end
      tag.div(safe_join(spans, " "))
    end

    # A run's count by its name, with the word for it.
    def run_count(run, name, word, tone = nil) = [ run.number(name), "#{run.number(name)} #{word}", tone ]
  end
end
