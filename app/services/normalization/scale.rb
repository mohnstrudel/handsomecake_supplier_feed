module Normalization
  # Canonical "1:N" figure scales.
  #
  #   "1/6"       -> "1:6"
  #   "1:6/1:4"   -> ["1:6", "1:4"]
  #   "1：4 scale" -> "1:4"
  module Scale
    COLON = /(?<![\d.])1\s*:\s*(\d{1,3})(?![\d.])/
    # A slash may just as well belong to a date ("1/12/2026", "2026/1/12"),
    # which is never a scale.
    SLASH = %r{(?<![\d.])(?<!\d/)1\s*/\s*(\d{1,3})(?![\d.])(?!/\d)}
    PATTERN = Regexp.union(COLON, SLASH)

    module_function

    def parse_all(text)
      Text.matchable(text).tr("∶", ":").scan(PATTERN).flatten.compact.map { |denominator| "1:#{denominator.to_i}" }
          .reject { |scale| scale == "1:0" }.uniq
    end

    def parse(text)
      parse_all(text).first
    end
  end
end
