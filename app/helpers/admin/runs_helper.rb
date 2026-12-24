module Admin
  # The words of the page "Scheduled runs": the stages of the scheduled run,
  # what it does now, and what a run counted (ImportRun). The page's numbers
  # are the readers' (Imports::Automation); nothing is counted here.
  module RunsHelper
    # A stage as the ladder names it.
    STAGE_NAMES = { "off" => "Off", "dry_run" => "Dry runs", "drafts" => "Drafts", "activate" => "Activate" }.freeze

    # What the run does in a stage, in one sentence.
    STAGE_DOES = {
      "off" => "The scheduled run is off: it does nothing.",
      "dry_run" => "Every hour the run prepares products and tries out what a push to the shop would do. It creates nothing in the shop.",
      "drafts" => "Every hour the run prepares products, tries out what a push would do, and creates new products in the shop as drafts. Customers do not see a draft.",
      "activate" => "Every hour the run prepares products, creates new ones in the shop as drafts, and activates its own drafts once they have waited. From then on customers see them."
    }.freeze

    # Why nothing is written although an owner released it (Imports::Automation::Mode#held).
    HELD = {
      shop_not_named: "At the moment it writes nothing: no shop is released for its writes.",
      stopped: "At the moment it writes nothing: an administrator stopped it."
    }.freeze

    def stage_name(stage) = STAGE_NAMES.fetch(stage)

    # The sentences of the tile "What the run does": the stage, the stock, and what holds its writes back.
    def run_does(mode)
      stock = "It also keeps the shop's stock by itself." if mode.released.include?(:stock)
      held = HELD[mode.held] if mode.released.any?
      [ STAGE_DOES.fetch(mode.stage), stock, held ].compact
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
