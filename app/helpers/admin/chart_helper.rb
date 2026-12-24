module Admin
  # The geometry of the dashboard's cost chart (docs/design/README.md, "The
  # chart"): an SVG drawn on the server, one bar per day from a zero
  # baseline. Horizontal positions are percentages and vertical ones pixels,
  # so that the text keeps its size at every width. A cost is a BigDecimal
  # from the query to the attribute: it never becomes a Float (AGENTS.md,
  # rule 3).
  module ChartHelper
    # The chart is 200 px high: 12 px of air, 160 px of plot, the baseline,
    # and the day labels under it.
    HEIGHT = 200
    AIR = 12
    PLOT = 160
    BASELINE = AIR + PLOT
    LABELS_AT = 190
    # Five steps make the scale.
    STEPS_SHOWN = 5
    # A cost above 0 is seen: at least 2 px.
    LEAST = BigDecimal("2")
    # A bar is drawn this far past the baseline, where its box cuts it: the
    # top is round and the foot square.
    FOOT = 4
    # The room over the highest bar where each bar carries its cost.
    VALUE = 14
    # A step of the scale: 1, 2 or 5 times a power of ten, from 0.0001 to
    # 1,000 USD, with the decimals its labels need.
    STEPS = (-4..3).flat_map { |power| [ 1, 2, 5 ].map { |times| [ times * (BigDecimal("10")**power), [ -power, 0 ].max ] } }
                   .select { |step, _| step <= 1000 }.freeze
    # The scale of a period without any cost: up to 0.01 USD.
    EMPTY_STEP = [ BigDecimal("0.002"), 3 ].freeze

    # top: the cost the plot's height stands for. ticks: the grid lines, from
    # 0; none where each bar carries its cost.
    # bars: one per day, oldest first.
    Chart = Data.define(:top, :ticks, :bars)
    Tick = Data.define(:y, :label)
    # x, band: where the day's band starts and how wide it is, in per cent of
    # the plot. top, height: the bar's rectangle inside the plot's box, in
    # px; nil where the day draws no bar (no cost, or no record). label: the
    # day under the axis, where it is written; narrow: whether it is written
    # in a narrow chart too; label_x, label_anchor: where in the band the
    # label is put, and from which of its ends. text: the day in a sentence.
    # value, value_y: the cost written over the bar and where, or nil.
    Bar = Data.define(:day, :x, :band, :top, :height, :today, :label, :narrow, :label_x, :label_anchor, :text, :value, :value_y)
    # A day under the axis, written as the times and the date pill write a
    # day (UiHelper::DAY), without the year: "09 Dec".
    AXIS_DAY = "%d %b".freeze
    # A period of more days than this has bands narrower than "Today" is
    # long: its label ends where the plot ends, and never reaches past it.
    WIDE_BANDS = 7

    # The chart of the days of Ai::Budget#daily. The last day is today.
    # values: each bar carries its cost, and the highest reaches up to its
    # figure (seven days, as the preview has them); without, a scale of round
    # steps stands beside the bars (thirty, too narrow for a figure each).
    def cost_chart(days, values: false)
      costs = days.map(&:cost)
      costs.each { |cost| raise ArgumentError, "A cost is a BigDecimal, not a #{cost.class}." unless cost.nil? || cost.is_a?(BigDecimal) }

      largest = costs.compact.max || BigDecimal("0")
      step, decimals = scale(largest)
      top = values && largest.positive? ? largest * PLOT / (PLOT - VALUE) : step * STEPS_SHOWN
      band = BigDecimal("100") / days.size
      Chart.new(
        top: top,
        ticks: values ? [] : (0..STEPS_SHOWN).map { |index| Tick.new(y: BASELINE - (index * PLOT / STEPS_SHOWN), label: scale_label(step * index, decimals)) },
        bars: days.each_with_index.map { |day, index| bar(day, index, days.size, band, top, values) }
      )
    end

    # "15 Dec 2026: 0.1412 USD, 12 paid calls, 3 from the cache", or
    # "09 Dec 2026: no record": the label, the title and the readout of a day.
    def day_text(day)
      date = calendar_day(day.date)
      return "#{date}: no record" unless day.recorded

      "#{date}: #{usd(day.cost)}, #{pluralize(day.paid, 'paid call')}, #{day.cached} from the cache"
    end

    private

    # The smallest step whose fivefold reaches the largest day.
    def scale(largest)
      return EMPTY_STEP unless largest.positive?

      STEPS.find { |step, _| step * STEPS_SHOWN >= largest } || STEPS.last
    end

    def scale_label(value, decimals) = decimals.zero? ? value.to_i.to_s : Ai::Cost.format(value, decimals)

    def bar(day, index, count, band, top, values)
      today = index == count - 1
      height = bar_height(day.cost, top)
      Bar.new(
        day: day, x: (band * index).round(4).to_s("F"), band: band.round(4).to_s("F"),
        top: height && (PLOT - height).to_s("F"), height: height && (height + FOOT).to_s("F"),
        today: today, label: axis_label(day, index, count, today), narrow: narrow_label?(index, count),
        **label_place(today, count), text: day_text(day),
        value: (bar_value(day.cost) if values && day.recorded), value_y: (BASELINE - (height || 0) - 5).to_i
      )
    end

    # Two decimals over the bar; the sentence and the table have four. A cost
    # too small for them is said to be one.
    def bar_value(cost)
      return "0" if cost.zero?

      cost < BigDecimal("0.005") ? "<0.01" : Ai::Cost.format(cost, 2)
    end

    # A label stands under the middle of its band. Today is the last band:
    # where the bands are narrow, half of "Today" would stand outside the
    # plot, so it is written up to the band's end.
    def label_place(today, count)
      today && count > WIDE_BANDS ? { label_x: "100%", label_anchor: "end" } : { label_x: "50%", label_anchor: "middle" }
    end

    # In px of the plot, to a tenth. A cost never leaves BigDecimal here.
    def bar_height(cost, top)
      return nil if cost.nil? || !cost.positive?

      (cost * PLOT / top).round(1).clamp(LEAST, BigDecimal(PLOT))
    end

    # Seven days name every day; thirty name the first, every seventh and
    # today, less a day so close to today that the two would overlap.
    def axis_label(day, index, count, today)
      return "Today" if today
      return day.date.strftime(AXIS_DAY) if count <= WIDE_BANDS

      day.date.strftime(AXIS_DAY) if (index % 7).zero? && count - 1 - index > 3
    end

    # A narrow chart (a phone, half a small window) has room for fewer
    # labels: of seven days every second, counted from today; of thirty none
    # within a week of today. The stylesheet hides the others there
    # (`chart-label-wide`), so that no label runs into the next.
    def narrow_label?(index, count)
      back = count - 1 - index
      count <= WIDE_BANDS ? back.even? : back.zero? || back > 7
    end
  end
end
