module Normalization
  module Text
    module_function

    # Collapses all whitespace (including non-breaking and ideographic spaces).
    def squish(value)
      value.to_s.gsub(/[[:space:] 　​]+/, " ").strip
    end

    def presence(value)
      squish(value).presence
    end

    # Compatibility-normalised lowercase text for tolerant pattern matching
    # (full-width digits and punctuation become ASCII). Never stored.
    def matchable(value)
      squish(value.to_s.unicode_normalize(:nfkc)).downcase
    end
  end
end
