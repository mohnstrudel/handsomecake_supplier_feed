require "rails_helper"

RSpec.describe Normalization::ReleaseDate do
  def parsed(text)
    result = described_class.parse(text)
    result && [ result.precision, result.earliest, result.latest ]
  end

  describe ".parse" do
    context "with a quarter" do
      it "returns the latest day of the quarter as the date" do
        result = described_class.parse("Q3 2027")

        expect(result.precision).to eq("quarter")
        expect(result.date).to eq(Date.new(2027, 9, 30))
        expect(result.earliest).to eq(Date.new(2027, 7, 1))
        expect(result.latest).to eq(Date.new(2027, 9, 30))
        expect(result.raw).to eq("Q3 2027")
      end

      it "knows the bounds of every quarter" do
        expect(parsed("Q1 2026")).to eq([ "quarter", Date.new(2026, 1, 1), Date.new(2026, 3, 31) ])
        expect(parsed("Q2 2026")).to eq([ "quarter", Date.new(2026, 4, 1), Date.new(2026, 6, 30) ])
        expect(parsed("Q3 2026")).to eq([ "quarter", Date.new(2026, 7, 1), Date.new(2026, 9, 30) ])
        expect(parsed("Q4 2026")).to eq([ "quarter", Date.new(2026, 10, 1), Date.new(2026, 12, 31) ])
      end

      it "accepts the common spellings" do
        expected = [ "quarter", Date.new(2027, 7, 1), Date.new(2027, 9, 30) ]

        [ "2027 Q3", "3Q 2027", "Q3/2027", "q3 2027", "3rd quarter 2027", "Ｑ３ ２０２７", "Estimated release: Q3 2027" ].each do |text|
          expect(parsed(text)).to eq(expected), "expected #{text.inspect} to be Q3 2027"
        end
      end

      it "returns nil for a quarter that does not exist" do
        expect(described_class.parse("Q5 2027")).to be_nil
      end

      it "returns nil for a quarter without a year" do
        expect(described_class.parse("Q3")).to be_nil
      end
    end

    context "with a quarter range" do
      it "spans from the first day of the first quarter to the last day of the second" do
        result = described_class.parse("Q3-Q4 2027")

        expect(result.precision).to eq("range")
        expect(result.earliest).to eq(Date.new(2027, 7, 1))
        expect(result.date).to eq(Date.new(2027, 12, 31))
      end

      it "supports ranges that cross a year boundary" do
        expect(parsed("Q4 2026 - Q1 2027")).to eq([ "range", Date.new(2026, 10, 1), Date.new(2027, 3, 31) ])
      end

      it "accepts a leading year and other range separators" do
        expected = [ "range", Date.new(2027, 1, 1), Date.new(2027, 6, 30) ]

        expect(parsed("2027 Q1~Q2")).to eq(expected)
        expect(parsed("Q1 2027 to Q2 2027")).to eq(expected)
        expect(parsed("Q1–Q2 2027")).to eq(expected)
      end

      it "returns nil when the range runs backwards" do
        expect(described_class.parse("Q4 2027 - Q1 2027")).to be_nil
      end
    end

    context "with a half year" do
      it "parses the first half" do
        expected = [ "half", Date.new(2027, 1, 1), Date.new(2027, 6, 30) ]

        expect(parsed("H1 2027")).to eq(expected)
        expect(parsed("first half of 2027")).to eq(expected)
        expect(parsed("1st half 2027")).to eq(expected)
      end

      it "parses the second half" do
        expected = [ "half", Date.new(2027, 7, 1), Date.new(2027, 12, 31) ]

        expect(parsed("H2 2027")).to eq(expected)
        expect(parsed("second half 2027")).to eq(expected)
        expect(parsed("2027 H2")).to eq(expected)
      end
    end

    context "with a month" do
      it "parses abbreviated and full month names" do
        expected = [ "month", Date.new(2026, 12, 1), Date.new(2026, 12, 31) ]

        expect(parsed("Dec 2026")).to eq(expected)
        expect(parsed("December 2026")).to eq(expected)
        expect(parsed("Dec. 2026")).to eq(expected)
        expect(parsed("2026 Dec")).to eq(expected)
      end

      it "uses the real last day of the month" do
        expect(parsed("Sept. 2026")).to eq([ "month", Date.new(2026, 9, 1), Date.new(2026, 9, 30) ])
        expect(parsed("February 2027")).to eq([ "month", Date.new(2027, 2, 1), Date.new(2027, 2, 28) ])
        expect(parsed("Feb 2028")).to eq([ "month", Date.new(2028, 2, 1), Date.new(2028, 2, 29) ])
      end

      it "parses numeric months" do
        expected = [ "month", Date.new(2026, 12, 1), Date.new(2026, 12, 31) ]

        expect(parsed("2026-12")).to eq(expected)
        expect(parsed("12/2026")).to eq(expected)
      end

      it "returns nil for a month number that does not exist" do
        expect(described_class.parse("2026-13")).to be_nil
        expect(described_class.parse("13/2026")).to be_nil
        expect(described_class.parse("2026-00")).to be_nil
      end
    end

    context "with a full date" do
      it "parses ISO-style dates with day precision" do
        result = described_class.parse("2026-12-15")

        expect(result.precision).to eq("day")
        expect(result.earliest).to eq(Date.new(2026, 12, 15))
        expect(result.date).to eq(Date.new(2026, 12, 15))
      end

      it "accepts slash and dot separators" do
        expected = [ "day", Date.new(2026, 12, 15), Date.new(2026, 12, 15) ]

        expect(parsed("2026/12/15")).to eq(expected)
        expect(parsed("2026.12.15")).to eq(expected)
      end

      it "parses dates written with month names" do
        expected = [ "day", Date.new(2026, 12, 15), Date.new(2026, 12, 15) ]

        expect(parsed("15 December 2026")).to eq(expected)
        expect(parsed("December 15, 2026")).to eq(expected)
        expect(parsed("Dec 15th 2026")).to eq(expected)
      end

      it "parses a leap day only in a leap year" do
        expect(parsed("Feb 29 2028")).to eq([ "day", Date.new(2028, 2, 29), Date.new(2028, 2, 29) ])
        expect(described_class.parse("Feb 29 2027")).to be_nil
      end

      # Suspected application bug: ReleaseDate.half runs before full_date and its
      # /h\s*([12])\s*(20\d{2})/ branch matches the "h 2 2027" inside "march 2 2027".
      it "parses \"March <1|2>, <year>\" as a day, not as a half year" do
        expect(parsed("March 2, 2027")).to eq([ "day", Date.new(2027, 3, 2), Date.new(2027, 3, 2) ])
        expect(parsed("March 1, 2027")).to eq([ "day", Date.new(2027, 3, 1), Date.new(2027, 3, 1) ])
      end

      it "returns nil for dates that do not exist" do
        expect(described_class.parse("2026-02-30")).to be_nil
        expect(described_class.parse("31 February 2026")).to be_nil
        expect(described_class.parse("June 31, 2026")).to be_nil
        expect(described_class.parse("2026-12-32")).to be_nil
        expect(described_class.parse("2026-12-00")).to be_nil
      end
    end

    context "with a year only" do
      it "spans the whole year" do
        result = described_class.parse("2026")

        expect(result.precision).to eq("year")
        expect(result.earliest).to eq(Date.new(2026, 1, 1))
        expect(result.date).to eq(Date.new(2026, 12, 31))
      end

      it "keeps year precision for vague qualifiers" do
        expect(parsed("late 2026")).to eq([ "year", Date.new(2026, 1, 1), Date.new(2026, 12, 31) ])
        expect(parsed("End of 2026")).to eq([ "year", Date.new(2026, 1, 1), Date.new(2026, 12, 31) ])
      end
    end

    context "with an unknown date" do
      it "returns nil for TBA-style placeholders" do
        [ "TBA", "tba", "TBD", "TBC", "Unknown", "N/A", "To be announced", "to be determined", "-", "—" ].each do |text|
          expect(described_class.parse(text)).to be_nil, "expected #{text.inspect} to be unknown"
        end
      end

      it "returns nil for nil and blank text" do
        expect(described_class.parse(nil)).to be_nil
        expect(described_class.parse("")).to be_nil
        expect(described_class.parse("   ")).to be_nil
      end

      it "returns nil for text that is not a date" do
        expect(described_class.parse("soon")).to be_nil
        expect(described_class.parse("while stocks last")).to be_nil
      end
    end

    it "preserves the whitespace-normalised raw text" do
      expect(described_class.parse("  Q3   2027 ").raw).to eq("Q3 2027")
      expect(described_class.parse("Estimated release: Q3 2027").raw).to eq("Estimated release: Q3 2027")
    end

    it "always reports the latest consistent day as the date" do
      [ "Q3 2027", "Q3-Q4 2027", "H1 2027", "Dec 2026", "2026-12-15", "2026" ].each do |text|
        result = described_class.parse(text)

        expect(result.date).to eq(result.latest)
        expect(result.earliest).to be <= result.latest
      end
    end
  end

  describe ".unknown?" do
    it "is true for placeholders and blank text" do
      [ "TBA", "tbd", "TBC", "unknown", "N/A", "to be announced", "-", "", nil ].each do |text|
        expect(described_class.unknown?(text)).to be(true), "expected #{text.inspect} to be unknown"
      end
    end

    it "is false for a real estimate" do
      expect(described_class.unknown?("Q3 2027")).to be(false)
    end

    it "is false for unreadable text, so it can be reported instead of silently dropped" do
      expect(described_class.unknown?("soon")).to be(false)
      expect(described_class.unknown?("2026-02-30")).to be(false)
    end
  end
end
