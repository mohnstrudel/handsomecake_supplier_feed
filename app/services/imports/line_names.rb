module Imports
  # Which lines of "What the letters stand for" are names and stay as they
  # are in every language, and whether a translated line kept the names it
  # has (#117, the plan's part 3; docs/IMPORT.md, "The languages of a line").
  #
  #   names = Imports::LineNames.for(prepared)
  #   names.name?("Kim Dokja")               # => true: the title or the character has it
  #   names.name?("Extra Kim Dokja Bust")    # => false: "extra" and "bust" are words
  #   names.kept?("Extra Kim Dokja Bust", "Zusätzliche Kim-Dokja-Büste")   # => true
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

    # values: the shop's entries (ShopValues), for a caller that reads many products.
    def self.for(prepared, product = prepared.supplier_product, values: ShopValues.new)
      franchise = prepared.franchise
      new(title: product&.original_title, characters: prepared.character, franchises: [ franchise&.name, franchise&.official_name ], values: values)
    end

    # characters: the prepared character, "Kim Dokja & Yoo Joonghyuk" for several.
    def initialize(title:, characters:, franchises:, values:)
      @names = [ *characters.to_s.split(VariantPair::JOIN), *franchises ].map { |name| words(name) }.reject(&:empty?).uniq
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

    # Whether every whole name of a character or the franchise the line has
    # is in its translation too. An ending may follow ("Kim Dokjas Büste").
    def kept?(text, translation)
      line, other = [ text, translation ].map { |said| "-#{words(said).join('-')}" }
      @names.map { |name| "-#{name.join('-')}" }.all? { |name| !"#{line}-".include?("#{name}-") || other.include?(name) }
    end

    private

    # An apostrophe parts two words: "le buste d'Ace" has "Ace".
    def words(text) = Names.slug(text.to_s.gsub(Names::APOSTROPHES, " ")).split("-")

    def shop_words
      @shop_words ||= %w[edition color].flat_map { |kind| @values.names(kind) }.flat_map { |entry| words(entry) }.select { |word| word.match?(/\A[a-z]{3,}\z/) } - VariantPair::GLUE
    end
  end
end
