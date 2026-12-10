module Imports
  # Names as keys: for SKUs, and for finding a name again that is written a
  # little differently.
  module Names
    APOSTROPHES = /['’‘`´]/

    module_function

    #   "WeArtDoing Studio"       -> "weartdoing-studio"
    #   "Lana's mother & Tangela" -> "lanas-mother-tangela"
    # Empty when the text has no Latin letters or digits.
    def slug(text)
      ascii = I18n.transliterate(text.to_s.unicode_normalize(:nfkc).gsub(APOSTROPHES, ""), replacement: " ")
      ascii.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    end

    # The same key for the same words in any order: a person's name is
    # written family name first by some and last by others.
    def person_key(text)
      slug(text).split("-").sort.join(" ")
    end

    # The same key for a title however it is spaced or punctuated:
    # "Re:Zero", "Re Zero" and "ReZero" are one. A title without Latin
    # letters is its own key.
    def title_key(text)
      slug(text).delete("-").presence || text.to_s.unicode_normalize(:nfkc).downcase.squish
    end
  end
end
