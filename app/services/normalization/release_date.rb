require "date"

module Normalization
  # Normalises estimated release dates while keeping their real precision.
  #
  #   "Q3 2027"        -> precision "quarter", 2027-07-01 .. 2027-09-30
  #   "Dec 2026"       -> precision "month",   2026-12-01 .. 2026-12-31
  #   "Q4 2026-Q1 2027"-> precision "range"
  #   "TBA", ""        -> nil (unknown is not an error)
  #
  # `date` is the *latest* day consistent with the estimate, which is the value
  # stored in products.release_date. The raw text is always preserved separately.
  module ReleaseDate
    Result = Data.define(:raw, :precision, :earliest, :latest) do
      def date = latest
    end

    MONTHS = {
      "jan" => 1, "january" => 1, "feb" => 2, "february" => 2, "mar" => 3, "march" => 3, "apr" => 4, "april" => 4,
      "may" => 5, "jun" => 6, "june" => 6, "jul" => 7, "july" => 7, "aug" => 8, "august" => 8,
      "sep" => 9, "sept" => 9, "september" => 9, "oct" => 10, "october" => 10, "nov" => 11, "november" => 11,
      "dec" => 12, "december" => 12
    }.freeze
    MONTH_NAMES = MONTHS.keys.sort_by { |name| -name.length }.join("|")
    YEAR = /(20\d{2})/
    UNKNOWN = /\A(tba|tbd|tbc|unknown|n\/a|na|-|—|to be (announced|determined|confirmed))\z/
    QUARTER = /(?:q\s*([1-4])|([1-4])\s*q|([1-4])(?:st|nd|rd|th)\s+quarter)/

    module_function

    def parse(text)
      raw = Text.squish(text)
      value = Text.matchable(raw).tr(",", " ").gsub(/\s+/, " ")
      return nil if value.empty? || value.match?(UNKNOWN)

      numeric = numeric_date(value)
      # "05/06/2026" is 5 June or 6 May depending on the writer: not guessed.
      return nil if numeric == :ambiguous

      result = quarter_range(value) || quarter(value) || half(value) || numeric || full_date(value) || month(value) || year_only(value)
      return nil if result.nil?

      earliest, latest, precision = result
      return nil unless earliest && latest && earliest <= latest

      Result.new(raw: raw, precision: precision, earliest: earliest, latest: latest)
    rescue Date::Error
      nil
    end

    def unknown?(text)
      value = Text.matchable(text)
      value.empty? || value.match?(UNKNOWN)
    end

    def quarter_range(value)
      # "Q3-Q4 2027", "Q4 2026 - Q1 2027", "2027 Q1~Q2"
      match = value.match(/#{QUARTER}\s*#{YEAR}?\s*(?:-|~|to|–|—|\/)\s*#{QUARTER}\s*#{YEAR}?/) or return nil
      first_q = (match[1] || match[2] || match[3]).to_i
      second_q = (match[5] || match[6] || match[7]).to_i
      trailing_year = match[8] || value[YEAR, 1]
      return nil unless trailing_year

      second_year = (match[8] || trailing_year).to_i
      first_year = (match[4] || second_year).to_i
      [ quarter_bounds(first_year, first_q).first, quarter_bounds(second_year, second_q).last, "range" ]
    end

    def quarter(value)
      match = value.match(/#{QUARTER}\s*[\/-]?\s*#{YEAR}/) || value.match(/#{YEAR}\s*[\/-]?\s*#{QUARTER}/) or return nil
      numbers = match.captures.compact.map(&:to_i)
      year = numbers.find { |n| n >= 2000 }
      number = numbers.find { |n| n.between?(1, 4) }
      return nil unless year && number

      [ *quarter_bounds(year, number), "quarter" ]
    end

    def half(value)
      # "h" must stand alone: the "h 2" inside "march 2 2027" is not a half-year.
      match = value.match(/(?:(?<![a-z])h\s*([12])(?!\d)|(first|second|1st|2nd) half(?: of)?)\s*#{YEAR}/) ||
              value.match(/#{YEAR}\s*(?:(?<![a-z])h\s*([12])(?!\d)|(first|second|1st|2nd) half)/) or return nil
      year = match.captures.compact.find { |c| c.match?(/\A20\d{2}\z/) }.to_i
      token = match.captures.compact.find { |c| !c.match?(/\A20\d{2}\z/) }
      first = %w[1 first 1st].include?(token)
      first ? [ Date.new(year, 1, 1), Date.new(year, 6, 30), "half" ] : [ Date.new(year, 7, 1), Date.new(year, 12, 31), "half" ]
    end

    # Day and month written as numbers before the year ("15/12/2026"). Usable
    # only when the order is beyond doubt, i.e. one of the two cannot be a month.
    def numeric_date(value)
      match = value.match(/(?<!\d)(\d{1,2})[-\/.](\d{1,2})[-\/.]#{YEAR}(?!\d)/) or return nil
      first, second, year = match[1].to_i, match[2].to_i, match[3].to_i

      day, month_number =
        if first > 12 && second <= 12 then [ first, second ]
        elsif second > 12 && first <= 12 then [ second, first ]
        elsif first == second then [ first, second ]
        else return :ambiguous
        end
      date = Date.new(year, month_number, day)
      [ date, date, "day" ]
    end

    def full_date(value)
      if (match = value.match(/\b#{YEAR}[-\/.](\d{1,2})[-\/.](\d{1,2})\b/))
        date = Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
      elsif (match = value.match(/\b(\d{1,2})(?:st|nd|rd|th)?\s+(#{MONTH_NAMES})\.?\s+#{YEAR}\b/))
        date = Date.new(match[3].to_i, MONTHS.fetch(match[2]), match[1].to_i)
      elsif (match = value.match(/\b(#{MONTH_NAMES})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\s+#{YEAR}\b/))
        date = Date.new(match[3].to_i, MONTHS.fetch(match[1]), match[2].to_i)
      else
        return nil
      end
      [ date, date, "day" ]
    end

    def month(value)
      if (match = value.match(/\b(#{MONTH_NAMES})\.?\s*#{YEAR}\b/))
        year, number = match[2].to_i, MONTHS.fetch(match[1])
      elsif (match = value.match(/\b#{YEAR}\s*(#{MONTH_NAMES})\b/))
        year, number = match[1].to_i, MONTHS.fetch(match[2])
      elsif (match = value.match(/\b#{YEAR}[-\/.](\d{1,2})\b/))
        year, number = match[1].to_i, match[2].to_i
      elsif (match = value.match(/\b(\d{1,2})[-\/.]#{YEAR}\b/))
        year, number = match[2].to_i, match[1].to_i
      else
        return nil
      end
      return nil unless number.between?(1, 12)

      [ Date.new(year, number, 1), Date.new(year, number, -1), "month" ]
    end

    def year_only(value)
      match = value.match(/\A(?:(?:early|mid|late|end of|year)\s+)?#{YEAR}\z/) or return nil
      year = match[1].to_i
      [ Date.new(year, 1, 1), Date.new(year, 12, 31), "year" ]
    end

    def quarter_bounds(year, number)
      first_month = (number - 1) * 3 + 1
      [ Date.new(year, first_month, 1), Date.new(year, first_month + 2, -1) ]
    end
  end
end
