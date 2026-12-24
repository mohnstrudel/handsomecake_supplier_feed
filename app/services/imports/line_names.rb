module Imports
  # Which lines of "What the letters stand for" are names and stay as they
  # are in every language, and whether a translated line kept the names it
  # has (#117, the plan's part 3; docs/IMPORT.md, "The languages of a line").
  #
  #   names = Imports::LineNames.for(prepared)
  #   names.name?("Kim Dokja")               # => true: the title or the character has it
  #   names.name?("Extra Kim Dokja Bust")    # => false: "extra" and "bust" are words
  #   names.kept?("Extra Kim Dokja Bust", "Zusätzliche Kim-Dokja-Büste")   # => true
  #   names.kept?("one piece swimsuit", "Einteiliger Badeanzug")           # => true: no name stands there, whatever the franchise
  #
  # Pure: it compares words and asks nobody. In doubt a line is no name: it
  # is then translated, and the translation is told to keep names.
  class LineNames
    # Words that are no name though the title may have them ("Red dress",
    # "with LED"): the lists #116 has for what is no figure, and the words of
    # the shop's own editions and colours.
    WORDS = (
      VariantPair::TRADE + VariantPair::NOUNS + VariantPair::NEGATIONS + VariantPair::ONLY + VariantPair::SALE + VariantPair::SIZES + VariantPair::SET_WORDS +
      VariantPair::GROUP + VariantProposal::SCOPE_WORDS + [ VariantPair::WITH, VariantPair::YES ]
    ).uniq.freeze
    # Words a name may be made of that are words of any line too: "One
    # Piece" the franchise, "One Piece Swimsuit" the swimsuit.
    COUNTED = %w[one two three four five six seven eight nine ten first second third piece].freeze
    # Words of a title or a name that describe what a statue looks like, or
    # join words: a phrase from the photos may have them (#any_in?). Closed,
    # with examples in the spec; a word missing here costs a line.
    LOOKS = %w[
      dress skirt coat cloak cape robe kimono jacket shirt suit hat hood mask glasses scarf gloves boots socks stockings bikini swimwear armored
      wings tail horns ears eyes smile smiling angry calm crying closed open long short curly straight ponytail braid braids
      pose posing sitting standing lying kneeling running jumping flying fighting sleeping
      red blue green yellow orange purple pink black white grey gray brown gold golden silver dark light
      and of the in on at to a an with by from for
    ].freeze

    # values: the shop's entries (ShopValues), for a caller that reads many products.
    def self.for(prepared, product = prepared.supplier_product, values: ShopValues.new)
      franchise = prepared.franchise
      new(title: product&.original_title, characters: prepared.character, franchises: [ franchise&.name, franchise&.official_name ], values: values)
    end

    # characters: the prepared character, "Kim Dokja & Yoo Joonghyuk" for several.
    def initialize(title:, characters:, franchises:, values:)
      @written = [ *characters.to_s.split(VariantPair::JOIN), *franchises ].map { |name| tokens(name) }.reject(&:empty?).uniq
      @names = @written.map { |name| name.map(&:last) }.uniq
      @known = (words(title) + @names.flatten).uniq
      @values = values
    end

    # The whole name of a character or of the franchise; or nothing but
    # words of the title, a character or the franchise, none of them a word
    # that is no name.
    def name?(text)
      found = words(text)
      return false if found.empty?

      @names.include?(found) || ((found - @known).empty? && !found.intersect?(WORDS) && !found.intersect?(shop_words))
    end

    # Whether a word of the title, a character or the franchise stands in the
    # text that may be a name: any but the words above, and the shop's own
    # colours and editions. For a model's phrase, which names nobody (#117).
    def any_in?(text) = ((words(text) & @known) - WORDS - COUNTED - LOOKS - shop_words).any?

    # Whether every name of a character or the franchise that surely stands
    # in the line (#stands?) is in its translation too. An ending may follow
    # ("Kim Dokjas Büste"). In doubt nothing is asked of the translation.
    def kept?(text, translation)
      line = tokens(text)
      other = "-#{words(translation).join('-')}"
      @written.all? { |name| !stands?(name, line) || other.include?("-#{name.map(&:last).join('-')}") }
    end

    private

    # Whether the name stands in the line as a name: whole, written with the
    # capitals it has, and nothing else it could be. A name of several words
    # is one ("Extra Kim Dokja Bust"); a single word only behind the first
    # word of a line whose other words are written small ("with Angel
    # wings", not "Angel wings"). Never a name with a word any line may have:
    # a colour or an edition of the shop, a word of the trade, a number.
    def stands?(name, line)
      slugs = name.map(&:last)
      return false if slugs.intersect?(WORDS) || slugs.intersect?(COUNTED) || slugs.intersect?(shop_words)

      (0..line.size - name.size).any? do |at|
        found = line[at, name.size]
        next false unless found.map(&:last) == slugs && found.zip(name).all? { |(said, _), (written, _)| !capital?(written) || capital?(said) }

        name.size > 1 || (at.positive? && capital?(found.first.first) && (line - found).none? { |said, _| capital?(said) })
      end
    end

    def capital?(word) = word.match?(/\A\p{Lu}/)

    # [[as written, compared], …]
    def tokens(text) = text.to_s.gsub(Names::APOSTROPHES, " ").split(/[^\p{L}\p{N}]+/).map { |word| [ word, Names.slug(word) ] }.reject { |_word, slug| slug.empty? }

    # An apostrophe parts two words: "le buste d'Ace" has "Ace".
    def words(text) = Names.slug(text.to_s.gsub(Names::APOSTROPHES, " ")).split("-")

    def shop_words
      @shop_words ||= %w[edition color].flat_map { |kind| @values.names(kind) }.flat_map { |entry| words(entry) }.select { |word| word.match?(/\A[a-z]{3,}\z/) } - VariantPair::GLUE
    end
  end
end
