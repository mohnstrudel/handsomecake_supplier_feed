module Admin
  # The one list of the tab "History" (#77, PR 4b; owner, decision AJ): what the supplier changed, what a person
  # decided and what the preparation did, newest first. It orders three lists the action loaded and nothing else:
  # it asks the database nothing and counts nothing (the model work's totals are the head's).
  module HistoryHelper
    # Where two entries carry the same time, the later cause stands first in a list that reads newest first: a
    # person decides about what the preparation made, and the preparation follows what the supplier changed.
    KINDS = %i[decision preparation supplier].freeze

    # One entry: its kind, its time, and what it is made of. A change and a decision are one row; the
    # preparation is the steps that finished one after another, in the order they finished.
    Entry = Data.define(:kind, :at, :rows) do
      def row = rows.first
      def steps = rows
    end

    # A step counts at the time it last finished; one that never finished is no entry (it is in the table of
    # the steps). Steps with nothing between them in the sorted list are one entry, at the time of the latest.
    def history_entries(changes, decisions, steps)
      rows = changes.map { |change| [ :supplier, change.detected_at, change ] } +
             decisions.map { |decision| [ :decision, decision.created_at, decision ] } +
             steps.select(&:finished_at).map { |step| [ :preparation, step.finished_at, step ] }
      sorted = rows.sort_by { |kind, at, row| [ -at.to_r, KINDS.index(kind), -row.id ] }

      sorted.chunk_while { |(kind, *), (following, *)| kind == :preparation && following == :preparation }.map do |chunk|
        kind, at, = chunk.first
        Entry.new(kind: kind, at: at, rows: chunk.map(&:last).reverse)
      end
    end

    # A decision's details as one line, as the tab always wrote them.
    def decision_details_text(decision)
      return take_over_details_text(decision.details) if decision.details["variants"].is_a?(Array)

      decision.details.map { |key, value| "#{key}: #{value.is_a?(Array) ? value.join(', ') : value}" }.join(" · ").truncate(300)
    end

    private

    # A take-over by variant, the units a person stated first and never cut
    # off; behind them what StoreMate's export proposed (#107).
    def take_over_details_text(details)
      variants = details["variants"]
      stated = variants.map { |variant| "#{variant['shop_variant'].to_s[/[^\/]+\z/]}: #{variant['own_units']} (the shop had #{variant['shop_had']})" }
      proposed = variants.filter_map do |variant|
        export = variant["export"] or next
        "#{variant['shop_variant'].to_s[/[^\/]+\z/]}: #{export['proposed'] || 'nothing'} (#{export['free']} free, #{export['unlinked_sales'] || 'not known how many'} sold and not linked)"
      end
      [ "the owner's own units: #{stated.join(', ')}", ("proposed by StoreMate's export: #{proposed.join(', ')}" if proposed.any?), "location: #{details['location']}" ].compact.join(" · ")
    end
  end
end
