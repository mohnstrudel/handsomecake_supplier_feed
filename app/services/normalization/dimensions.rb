require "bigdecimal"

module Normalization
  # Parses supplier size strings into centimetres.
  #
  #   "H68 W59 D42CM"                    -> { "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm" }
  #   "H27.5CM"                          -> { "height" => 27.5, "unit" => "cm" }
  #   "Height: 26.8 in, Width: 10 in"    -> converted to cm, "source_unit" => "in"
  #   "68 x 59 x 42 cm" (no axis labels) -> { "unlabeled" => [68, 59, 42], "unit" => "cm" }
  #
  # Returns nil when no unit or no number can be read: dimensions are never guessed.
  module Dimensions
    UNIT_FACTORS = { "cm" => BigDecimal("1"), "mm" => BigDecimal("0.1"), "m" => BigDecimal("100"), "in" => BigDecimal("2.54") }.freeze
    UNIT_ALIASES = {
      "cm" => "cm", "centimeter" => "cm", "centimeters" => "cm", "centimetre" => "cm", "centimetres" => "cm",
      "mm" => "mm", "millimeter" => "mm", "millimeters" => "mm",
      "m" => "m", "meter" => "m", "meters" => "m",
      "in" => "in", "inch" => "in", "inches" => "in", "\"" => "in"
    }.freeze
    AXES = {
      "h" => "height", "height" => "height", "tall" => "height",
      "w" => "width", "width" => "width", "wide" => "width",
      "d" => "depth", "depth" => "depth", "deep" => "depth",
      "l" => "length", "length" => "length", "long" => "length"
    }.freeze
    UNIT = /(centimet(?:er|re)s?|millimeters?|inch(?:es)?|meters?|cm|mm|in|m|")/
    NUMBER = /(\d+(?:\.\d+)?)/
    AXIS = /(height|width|depth|length|tall|wide|deep|long|h|w|d|l)/
    LABEL_FIRST = /(?<![a-z])#{AXIS}\s*[:=]?\s*#{NUMBER}\s*#{UNIT}?(?![a-z])/
    VALUE_FIRST = /#{NUMBER}\s*#{UNIT}?\s*\(?\s*#{AXIS}\s*\)?(?![a-z])/
    KEYS = %w[height width depth length].freeze

    module_function

    def parse(text)
      raw = Text.squish(text)
      return nil if raw.empty?

      value = Text.matchable(raw).tr(",", ".").gsub(/[×*]/, "x")
      labeled = labeled_values(value)
      shared_unit = trailing_unit(value)

      result =
        if labeled.any?
          convert_labeled(labeled, shared_unit)
        else
          convert_unlabeled(value, shared_unit)
        end
      return nil if result.nil?

      result.merge("raw" => raw)
    end

    def labeled_values(value)
      found = {}
      value.scan(LABEL_FIRST) { |axis, number, unit| found[AXES.fetch(axis)] ||= [ number, unit ] }
      return found if found.any?

      value.scan(VALUE_FIRST) { |number, unit, axis| found[AXES.fetch(axis)] ||= [ number, unit ] }
      found
    end

    def convert_labeled(labeled, shared_unit)
      units = labeled.values.filter_map { |(_, unit)| UNIT_ALIASES[unit] }.uniq
      unit = units.first || shared_unit
      return nil if unit.nil? || units.size > 1

      result = {}
      KEYS.each do |key|
        next unless labeled.key?(key)

        result[key] = to_cm(labeled[key].first, unit)
      end
      result.merge(unit_info(unit))
    end

    def convert_unlabeled(value, shared_unit)
      return nil if shared_unit.nil?

      numbers = value.scan(/#{NUMBER}\s*#{UNIT}?(?:\s*x\s*|\s*\z|\s+)/).map(&:first)
      return nil unless value.match?(/\d\s*(?:#{UNIT.source})?\s*x\s*\d/) && numbers.size.between?(2, 3)

      { "unlabeled" => numbers.map { |number| to_cm(number, shared_unit) } }.merge(unit_info(shared_unit))
    end

    def trailing_unit(value)
      units = value.scan(/\d\s*#{UNIT}(?![a-z])/).flatten.filter_map { |unit| UNIT_ALIASES[unit] }.uniq
      units.size == 1 ? units.first : nil
    end

    def unit_info(unit)
      unit == "cm" ? { "unit" => "cm" } : { "unit" => "cm", "source_unit" => unit }
    end

    def to_cm(number, unit)
      value = (BigDecimal(number) * UNIT_FACTORS.fetch(unit)).round(2)
      value.frac.zero? ? value.to_i : value.to_f
    end
  end
end
