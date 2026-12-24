require "rails_helper"

# The geometry of the dashboard's cost chart (#77, PR 2; docs/design/README.md,
# "The chart"): the scale, a bar's height, which days draw a bar, and the
# words of a day. A cost stays a BigDecimal all the way.
RSpec.describe Admin::ChartHelper, type: :helper do
  let(:today) { Date.new(2026, 12, 15) }

  def day(date, cost, paid: 1, cached: 0, recorded: true)
    cost = BigDecimal(cost) if cost.is_a?(String)
    Ai::Budget::Day.new(date: date, cost: cost, paid: recorded ? paid : nil, cached: recorded ? cached : nil, recorded: recorded)
  end

  # The days up to today with these costs, oldest first; nil is a day without a record.
  def days(*costs)
    costs.each_with_index.map { |cost, index| day(today - (costs.size - 1 - index), cost, recorded: !cost.nil?) }
  end

  def chart(*costs) = helper.cost_chart(days(*costs))

  describe "the scale" do
    # largest day => [ top, the labels of its six grid lines ]
    {
      "0" => [ "0.01", %w[0.000 0.002 0.004 0.006 0.008 0.010] ],
      "0.0001" => [ "0.0005", %w[0.0000 0.0001 0.0002 0.0003 0.0004 0.0005] ],
      "0.05" => [ "0.05", %w[0.00 0.01 0.02 0.03 0.04 0.05] ],
      "0.1412" => [ "0.25", %w[0.00 0.05 0.10 0.15 0.20 0.25] ],
      "0.3" => [ "0.5", %w[0.0 0.1 0.2 0.3 0.4 0.5] ],
      "3" => [ "5", %w[0 1 2 3 4 5] ],
      "250" => [ "250", %w[0 50 100 150 200 250] ]
    }.each do |largest, (top, labels)|
      it "reaches #{top} USD for a largest day of #{largest} USD" do
        drawn = chart("0", largest, "0")

        expect(drawn.top).to eq(BigDecimal(top))
        expect(drawn.ticks.map(&:label)).to eq(labels)
        expect(drawn.ticks.map(&:y)).to eq([ 172, 140, 108, 76, 44, 12 ])
      end
    end

    it "is the scale of no cost where no day has a record" do
      expect(chart(nil, nil, nil)).to have_attributes(top: BigDecimal("0.01"))
    end

    it "ends at steps of 1,000 USD, and keeps a bar inside the plot beyond that" do
      drawn = chart("0", "9000")

      expect(drawn.top).to eq(BigDecimal("5000"))
      expect(drawn.bars.last).to have_attributes(top: "0.0", height: "164.0")
    end

    it "takes the smallest step whose fivefold reaches the largest day, to the cent" do
      expect(chart("0.25").top).to eq(BigDecimal("0.25"))
      expect(chart("0.2501").top).to eq(BigDecimal("0.5"))
    end
  end

  # Seven days, as the preview has them (#111): no scale beside the bars, each carries its cost.
  describe "with the costs over the bars" do
    def valued(*costs) = helper.cost_chart(days(*costs), values: true)

    it "draws no grid line, lets the largest day fill the plot but for the room of its figure, and writes each figure over its bar" do
      drawn = valued("0.125", "0.25", "0.0625")

      expect(drawn.ticks).to eq([])
      expect(drawn.bars.map { |bar| [ bar.top, bar.height ] }).to eq([ [ "87.0", "77.0" ], [ "14.0", "150.0" ], [ "123.5", "40.5" ] ])
      expect(drawn.bars.map(&:value)).to eq(%w[0.13 0.25 0.06])
      expect(drawn.bars.map(&:value_y)).to eq([ 94, 21, 130 ])
      expect(drawn.top).to be_a(BigDecimal)
    end

    it "says 0 of a day without a cost, less than a cent of a small one, and nothing of a day without a record" do
      expect(valued(nil, "0", "0.0049", "0.005", "12.345").bars.map(&:value)).to eq([ nil, "0", "<0.01", "0.01", "12.35" ])
      expect(valued(nil, nil).bars.map(&:height)).to eq([ nil, nil ])
      expect(valued("0", "0").bars.map(&:value_y).uniq).to eq([ 167 ])
    end

    it "writes no figure without being asked" do
      expect(chart("0.25").bars.map(&:value)).to eq([ nil ])
    end
  end

  describe "a bar" do
    it "is as high as its cost is of the scale, to a tenth of a pixel, and stands on the baseline with its foot cut off" do
      bars = chart("0.125", "0.25", "0.1412").bars

      # 160 px of plot for 0.25 USD; the rectangle goes 4 px past the baseline, where its box cuts it.
      expect(bars.map { |bar| [ bar.top, bar.height ] }).to eq([ [ "80.0", "84.0" ], [ "0.0", "164.0" ], [ "69.6", "94.4" ] ])
    end

    it "is at least 2 px high for a cost above 0" do
      bar = chart("0.00000001", "250").bars.first

      expect(bar).to have_attributes(top: "158.0", height: "6.0")
    end

    it "is not drawn for a cost of 0, nor for a day without a record" do
      bars = chart(nil, "0", "0.05").bars

      expect(bars.map(&:height)).to eq([ nil, nil, "164.0" ])
      expect(bars.map(&:top)).to eq([ nil, nil, "0.0" ])
      expect(bars.map { |bar| bar.day.recorded }).to eq([ false, true, true ])
    end

    it "takes a band of the plot's width in per cent, oldest first" do
      expect(chart("0", "0", "0", "0").bars.map { |bar| [ bar.x, bar.band ] }).to eq([ %w[0.0 25.0], %w[25.0 25.0], %w[50.0 25.0], %w[75.0 25.0] ])
      thirty = helper.cost_chart((0...30).map { |index| day(today - (29 - index), "0.01") }).bars
      expect(thirty.map(&:band).uniq).to eq([ "3.3333" ])
      expect(thirty.last.x).to eq("96.6667")
    end

    it "marks today, the last day, and no other" do
      expect(chart("0.01", "0.02", "0.03").bars.map(&:today)).to eq([ false, false, true ])
    end
  end

  describe "the labels of the days" do
    it "names every day of seven, and today as Today" do
      expect(chart(*[ "0.01" ] * 7).bars.map(&:label)).to eq([ "09 Dec", "10 Dec", "11 Dec", "12 Dec", "13 Dec", "14 Dec", "Today" ])
    end

    it "names the first, every seventh and today of thirty, and none so close to today that the two would overlap" do
      labels = helper.cost_chart((0...30).map { |index| day(today - (29 - index), "0.01") }).bars.map(&:label)

      expect(labels.each_with_index.filter_map { |label, index| [ index, label ] if label }).to eq(
        [ [ 0, "16 Nov" ], [ 7, "23 Nov" ], [ 14, "30 Nov" ], [ 21, "07 Dec" ], [ 29, "Today" ] ]
      )
    end

    # A label is about 41 px wide: a card of a phone has some 30 px a day for seven days, and 7 px for thirty.
    it "keeps every second day of seven in a narrow chart, counted from today" do
      bars = chart(*[ "0.01" ] * 7).bars

      expect(bars.select(&:narrow).map(&:label)).to eq([ "09 Dec", "11 Dec", "13 Dec", "Today" ])
    end

    # "Today" in bold is some 36 px long; a day of thirty has some 17 px in the widest card. Under the middle of the
    # last band, half of it would stand outside the plot.
    it "puts a label under the middle of its band, and today's of thirty days up to the plot's end" do
      seven = chart(*[ "0.01" ] * 7).bars
      thirty = helper.cost_chart((0...30).map { |index| day(today - (29 - index), "0.01") }).bars

      expect(seven.map { |bar| [ bar.label_x, bar.label_anchor ] }.uniq).to eq([ [ "50%", "middle" ] ])
      expect(thirty[0...-1].map { |bar| [ bar.label_x, bar.label_anchor ] }.uniq).to eq([ [ "50%", "middle" ] ])
      expect(thirty.last).to have_attributes(label: "Today", today: true, label_x: "100%", label_anchor: "end")
      expect(helper.cost_chart((0...8).map { |index| day(today - (7 - index), "0.01") }).bars.last).to have_attributes(label_x: "100%", label_anchor: "end")
    end

    it "keeps today and the labels more than a week before it of thirty in a narrow chart" do
      bars = helper.cost_chart((0...30).map { |index| day(today - (29 - index), "0.01") }).bars

      expect(bars.select { |bar| bar.label && bar.narrow }.map(&:label)).to eq([ "16 Nov", "23 Nov", "30 Nov", "07 Dec", "Today" ])
      expect(bars.select { |bar| bar.label && !bar.narrow }).to eq([])
    end
  end

  describe "#day_text" do
    it "says a day's cost, its paid calls and its answers from the cache in one sentence" do
      expect(helper.day_text(day(today, "0.1412", paid: 12, cached: 3))).to eq("15 Dec 2026: 0.1412 USD, 12 paid calls, 3 from the cache")
      expect(helper.day_text(day(Date.new(2026, 12, 9), "0.02", paid: 1, cached: 0))).to eq("09 Dec 2026: 0.0200 USD, 1 paid call, 0 from the cache")
      expect(helper.day_text(day(today, "0", paid: 0, cached: 0))).to eq("15 Dec 2026: 0.0000 USD, 0 paid calls, 0 from the cache")
    end

    it "says of a day without a record that it has none, not that it cost nothing" do
      expect(helper.day_text(day(Date.new(2026, 12, 9), nil, recorded: false))).to eq("09 Dec 2026: no record")
      expect(chart(nil, "0.01").bars.map(&:text)).to eq([ "14 Dec 2026: no record", "15 Dec 2026: 0.0100 USD, 1 paid call, 0 from the cache" ])
    end
  end

  it "refuses a cost that is a Float, or anything else that is no BigDecimal" do
    expect { helper.cost_chart([ day(today, 0.1412) ]) }.to raise_error(ArgumentError, /BigDecimal, not a Float/)
    expect { helper.cost_chart([ day(today, 1) ]) }.to raise_error(ArgumentError, /not a Integer/)
    expect { helper.cost_chart([ day(today, "0.1412") ]) }.not_to raise_error
  end

  it "keeps every number it hands the page a string of digits or an Integer: no Float on the way into the drawing" do
    drawn = chart("0.1412", "0.0333", nil, "0.25")

    expect(drawn.bars.flat_map { |bar| [ bar.x, bar.band, bar.top, bar.height ] }.compact).to all(match(/\A\d+\.\d+\z/))
    expect(drawn.ticks.map(&:y)).to all(be_an(Integer))
    expect(drawn.top).to be_a(BigDecimal)
  end
end
