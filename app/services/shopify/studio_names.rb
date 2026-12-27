module Shopify
  # Whether two names of studios may be one studio, spelled differently
  # (#159; docs/SHOPIFY.md, "A studio under another spelling"). Pure
  # functions: no request, no database, no model, no score and no setting.
  #
  #   Shopify::StudioNames.alike("BanLia", "BonLia")   # => "one letter is different", or nil
  #
  # It keeps the scheduled run from creating a second entry for a studio the
  # shop has, and tells a person who creates one. It says that two names are
  # alike, never that they are one studio: that is a person's word. The rule
  # is built, not the owner's words, with an example per case in the spec:
  #
  # * the same key (Imports::Names.studio_key): "JacksHat", "JacksHat Studio";
  # * the same key once what stands in brackets is left out: "Badger Studio",
  #   "Badger (BGX) Studio";
  # * keys of MIN_LETTERS and more that are one letter apart: one more, one
  #   less, another one, or two neighbours swapped. Shorter ones are not
  #   compared so: "HB Studio" and "HC Studio" are two studios;
  # * two collaborations with a part in common: "Alpha Studios & True Works",
  #   "Alpha Studios x TWS" (Likeness::COLLABORATION says what one is).
  module StudioNames
    MIN_LETTERS = 5
    BRACKETS = /[(（\[［{【][^)）\]］}】]*[)）\]］}】]/

    # A name read once, to be compared with many. key: the name's own;
    # keys: that and, where it differs, the one without what stands in
    # brackets; parts: the studios of a collaboration, empty for any other name.
    Name = Data.define(:key, :keys, :parts)

    module_function

    def read(name)
      return name if name.is_a?(Name)

      without = name.to_s.gsub(BRACKETS, " ")
      # A name without a Latin letter or digit is its own key.
      key = Imports::Names.studio_key(name).presence || Imports::Names.title_key(name)
      plain = (Imports::Names.slug(without).split("-") - Imports::Names::STUDIO_WORDS).join.presence
      parts = Likeness.studio_parts(without).uniq
      Name.new(key: key.freeze, keys: [ key, plain ].compact.uniq.each(&:freeze).freeze, parts: (parts.size > 1 ? parts : []).each(&:freeze).freeze)
    end

    # What is alike, as words that follow a colon; nil where nothing is.
    def alike(one, other)
      one = read(one)
      other = read(other)
      return nil if one.key.empty? || other.key.empty?
      return "only a word like \"Studio\" is different" if one.key == other.key
      return "the names are the same without what stands in brackets" if one.keys.intersect?(other.keys)
      return "one letter is different" if one.keys.any? { |mine| other.keys.any? { |theirs| one_letter?(mine, theirs) } }

      "both name the same studio in a collaboration" if one.parts.any? && one.parts.intersect?(other.parts)
    end

    # Whether one letter more, less or other, or two neighbours swapped,
    # make one key the other. The letters both begin with are skipped: what
    # follows the first difference has to be the same.
    def one_letter?(first, second)
      return false if first.size < MIN_LETTERS || second.size < MIN_LETTERS || (first.size - second.size).abs > 1 || first == second

      first, second = second, first if first.size > second.size
      at = 0
      at += 1 while at < first.size && first[at] == second[at]
      return first[at..] == second[(at + 1)..] if first.size < second.size

      first[(at + 1)..] == second[(at + 1)..] ||
        (first[at] == second[at + 1] && first[at + 1] == second[at] && first[(at + 2)..] == second[(at + 2)..])
    end
  end
end
