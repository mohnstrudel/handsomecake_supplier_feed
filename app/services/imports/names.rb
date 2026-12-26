module Imports
  # Names as keys: for SKUs, and for finding a name again that is written a
  # little differently.
  module Names
    APOSTROPHES = /['’‘`´]/
    # Words that say a name is a studio's, and nothing about which studio
    # (owner, 2026-12-13, on #68): left out where two studios' names are
    # compared, so that "Ling Yue Studio" and "LingYue" are one. A short,
    # fixed list; a word is added by a change of the code, with a spec.
    STUDIO_WORDS = %w[studio studios toy toys].freeze

    module_function

    #   "WeArtDoing Studio"       -> "weartdoing-studio"
    #   "Lana's mother & Tangela" -> "lanas-mother-tangela"
    # Empty when the text has no Latin letters or digits.
    def slug(text)
      text = text.to_s
      # Most names are plain ASCII, which neither of the first two steps would change: the keys of a page's or a run's names are worked out by the ten thousand.
      text = I18n.transliterate(text.unicode_normalize(:nfkc).gsub(APOSTROPHES, ""), replacement: " ") unless text.ascii_only?
      text.delete("'`").downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    end

    # The same key for the same words in any order: a person's name is
    # written family name first by some and last by others.
    def person_key(text)
      slug(text).split("-").sort.join(" ")
    end

    # The letters and digits of a name, without spaces, hyphens and
    # punctuation: "Hu Tao" and "HuTao" are "hutao".
    def compact(text)
      slug(text).delete("-")
    end

    # A studio's name as a key: without STUDIO_WORDS, spaces, hyphens,
    # punctuation, case and accents (owner, 2026-12-13, on #68).
    #   "Ling Yue Studio", "LingYue", "LING-YUE Toys" -> "lingyue"
    # A name made of such words alone keeps them.
    def studio_key(text)
      words = slug(text).split("-")
      ((words - STUDIO_WORDS).presence || words).join
    end

    # Whether two names of a character agree: their words in any order, or
    # their letters once spaces and hyphens are gone (owner, 2026-12-13, on
    # #68: "Hu Tao" and "HuTao" are one). A name without Latin letters or
    # digits agrees with none.
    def same_person?(one, other)
      key = person_key(one)
      key.present? && (key == person_key(other) || compact(one) == compact(other))
    end

    # The same key for a title however it is spaced or punctuated:
    # "Re:Zero", "Re Zero" and "ReZero" are one. A title without Latin
    # letters is its own key.
    def title_key(text)
      slug(text).delete("-").presence || text.to_s.unicode_normalize(:nfkc).downcase.squish
    end

    # The words of a text a colour of the shop is looked for in, and of the
    # colour's own name: the shop has "Gray" and "Grey", one colour.
    #   "Dark Grey ver." -> ["dark", "gray", "ver"]
    def colour_words(text)
      slug(text).split("-").map { |word| word == "grey" ? "gray" : word }
    end
  end
end
