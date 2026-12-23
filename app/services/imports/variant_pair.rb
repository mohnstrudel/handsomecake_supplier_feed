module Imports
  # Two options of a listing that both give an edition, read as two
  # questions whose answers are put together (owner, 2026-12-23, #116: "Kim
  # Dokja ohne DLC -> Regular A, Yoo Joon ohne DLC -> Regular B, Kim mit dem
  # BüstenDLC -> exclusive A, Yoo mit BüstenDLC -> exclusive B, combo ohne
  # DLC -> combo, combo mit DLC -> combo (exclusive)"; docs/IMPORT.md, "Two
  # options that both give an edition"):
  #
  # * which tier: Regular, Deluxe or Exclusive as the supplier words them,
  #   or an extra that is there or not ("No" / "Extra … bust": Regular /
  #   Exclusive);
  # * which one: several figures or versions of equal standing, and at most
  #   one set of them.
  #
  #   pair = Imports::VariantPair.new(options: { "DLC" => [ "No", "Extra bust" ], "Version" => [ "A", "B", "Both" ] }, title: "…", values: values)
  #   pair.read?                     # => true
  #   pair.tier                      # => "DLC"
  #   pair.tier_of("Extra bust")     # => "Exclusive"
  #   pair.set?("Both")              # => true
  #   VariantPair.names("Exclusive", letter: "A")   # => ["Exclusive A"]
  #   VariantPair.names("Exclusive", letter: nil)   # => ["Exclusive Combo", "Combo (Exclusive)"]
  #
  # Pure, and words only: it reads the option values it is given against
  # the shop's entries, by closed lists, and asks nobody. Which letter a
  # value gets, whether the shop has a name, and what the variants hold are
  # Imports::VariantProposal's. A word is added to a list with an example in
  # the spec, and never to make one listing pass.
  class VariantPair
    # What an extra is called. "add-on" and "add on" are read as "addon".
    NOUNS = %w[dlc extra bonus addon].freeze
    # The value without the extra: the word alone, or before a noun ("No DLC").
    ABSENT = %w[no none without].freeze
    # The value with it: a noun first ("Extra … bust"), WITH and a noun
    # ("With DLC"), or YES alone.
    WITH = "with".freeze
    YES = "yes".freeze
    # An option so named offers figures of equal standing, whatever they are called.
    FIGURES = %w[figure figures character characters].freeze
    TIERS = [ ShopValues::DEFAULT_EDITION, ShopValues::DELUXE_EDITION, ShopValues::EXCLUSIVE_EDITION ].freeze
    ABSENT_TIER = ShopValues::DEFAULT_EDITION
    PRESENT_TIER = ShopValues::EXCLUSIVE_EDITION
    ADDON = /\badd[\s-]?ons?\b/i
    # What a tier is, in the words a person reads.
    RICHNESS = "Regular, Deluxe or Exclusive, or an extra that is there or not".freeze

    # The edition of a tier for one of several (a letter), or for the set of
    # them, as the shop may have it: "Regular A", "Exclusive B"; "Combo";
    # and for the set of a richer tier "Exclusive Combo", as the owner
    # created it (2026-12-23), or "Combo (Exclusive)", as the issue wrote
    # it. The first the shop has is taken, and the first is what a missing
    # entry is called.
    def self.names(tier, letter:)
      return [ "#{tier} #{letter}" ] if letter

      tier == ShopValues::DEFAULT_EDITION ? [ ShopValues::COMBO_EDITION ] : [ "#{tier} #{ShopValues::COMBO_EDITION}", "#{ShopValues::COMBO_EDITION} (#{tier})" ]
    end

    # Every name the rule can give, as keys: what a variant holds of them is
    # the rule's own, and is read anew from the supplier's words.
    def self.own_keys
      @own_keys ||= TIERS.flat_map { |tier| [ nil, *ShopValues::LETTERS ].flat_map { |letter| names(tier, letter: letter) } }.map { |name| Shopify::References.key(name) }.freeze
    end

    # What a person reads where two options each give an edition and are
    # not put together: what was not done, why, and what to do.
    def self.not_combined(names, why)
      "The options #{names.map { |name| "\"#{name}\"" }.to_sentence} were not combined into editions such as \"Regular A\": #{why}. Set the edition of each variant yourself."
    end

    # The letter of such a name, or nil: "Exclusive B" -> "B".
    def self.letter_of(edition)
      @letters ||= TIERS.product(ShopValues::LETTERS).to_h { |tier, letter| [ Shopify::References.key(names(tier, letter: letter).first), letter ] }.freeze
      @letters[Shopify::References.key(edition)]
    end

    def self.words(text) = Names.slug(text.to_s.gsub(ADDON, "addon").gsub(VariantReading::FILLER, " ")).split("-")

    attr_reader :tier, :which, :refusal, :why

    # options: { name => [ value, … ] } or pairs of them, the values without
    # a scale and in the supplier's order; title: the listing's; values:
    # Imports::ShopValues.
    def initialize(options:, title:, values:)
      @options = options.to_a.map { |name, texts| [ name.to_s, Array(texts).map(&:to_s) ] }
      @title = self.class.words(title)
      @values = values
      @reader = VariantReading.new(values)
      read
    end

    # Whether the two options are a tier and a which-one. Where they are
    # not, refusal says why, for a listing with more than one option.
    def read? = @tier.present? && @which.present?

    # "Regular", "Deluxe" or "Exclusive" for a value of the tier option.
    def tier_of(text) = @tiers.to_h[text.to_s]

    # Whether a value of the which-one option is the set of the others.
    def set?(text) = Shopify::References.key(@reader.call(text).edition) == Shopify::References.key(ShopValues::COMBO_EDITION) || text.to_s.match?(VariantProposal::SET)

    # The letter a value of the which-one option states itself: the value is
    # a letter after the filler words ("A", "Version B"), or begins with the
    # supplier's label ("A: Kim Dokja").
    def letter(text)
      bare = Shopify::References.key(text.to_s.gsub(VariantReading::FILLER, " ")).to_s
      bare.match?(/\A[a-z]\z/) ? bare.upcase : text.to_s[VariantReading::LETTER, 1]&.upcase
    end

    def values_of(name) = @options.to_h.fetch(name)

    private

    def read
      names = @options.map(&:first)
      return if names.size < 2
      return refuse(names, "that is done for exactly two options, and here #{names.size} have values to read") if names.size > 2

      tiers = @options.to_h { |name, texts| [ name, worded(texts) || extra(name, texts) ] }
      found = tiers.compact.keys
      return refuse(names, "both say how rich a version is (#{RICHNESS}), and none says which figure or version it is") if found.size == 2
      return refuse(names, no_tier) if found.empty?

      other = (names - found).first
      fault = which_fault(other, values_of(other))
      return refuse(names, fault) if fault

      @tier, @which, @tiers = found.first, other, tiers.fetch(found.first)
    end

    def refuse(names, why)
      @why = why
      @refusal = self.class.not_combined(names, why)
      nil
    end

    def quoted(names) = names.map { |name| "\"#{name}\"" }.to_sentence

    def no_tier
      several = @options.detect { |name, texts| extra_words?(name, texts) }
      return "\"#{several.first}\" offers an extra, but not in exactly two choices, one with it and one without" if several

      "neither says how rich a version is (#{RICHNESS})"
    end

    # Every value is Regular, Deluxe or Exclusive as code reads it (a
    # spelling, a supplier's letter before it), at least two, all different.
    def worded(texts)
      read = texts.map { |text| TIERS.detect { |tier| Shopify::References.key(tier) == Shopify::References.key(@reader.call(text).edition) } }
      texts.zip(read) if texts.size >= 2 && read.all? && read.uniq.size == read.size
    end

    # Exactly two values, one without the extra and one with it. A bare
    # "No", "None", "Without" or "Yes" counts only where the option's name
    # is a noun of the extra, or the other value names one.
    def extra(name, texts)
      return nil unless texts.size == 2

      words = texts.map { |text| self.class.words(text) }
      named = noun?(self.class.words(name)) || words.any? { |list| list.intersect?(NOUNS) }
      kinds = words.map { |list| kind(list, named) }
      texts.zip(kinds.map { |kind| kind == :absent ? ABSENT_TIER : PRESENT_TIER }) if kinds.tally == { absent: 1, present: 1 }
    end

    def kind(words, named)
      return (:absent if named) if words.one? && ABSENT.include?(words.first)
      return (:present if named) if words == [ YES ]
      return :absent if words.size == 2 && ABSENT.include?(words.first) && NOUNS.include?(words.last)

      :present if NOUNS.include?(words.first) || (words.first == WITH && NOUNS.include?(words.second))
    end

    # The option's name is a noun of the extra: "DLC", "Bonus", "Add-on".
    def noun?(words) = words.one? && NOUNS.include?(words.first)

    # An option that speaks of an extra, in whatever number of choices.
    def extra_words?(name, texts)
      noun?(self.class.words(name)) || texts.any? { |text| kind(self.class.words(text), false) }
    end

    # Why the other option does not offer one of several, or nil: at least
    # two values that are no set and at most one set; no value code reads as
    # a written-out edition or a colour of the shop; none with a word of a
    # tier or a noun of the extra; and for every value that is no set,
    # evidence that it names one of several.
    def which_fault(name, texts)
      sets, single = texts.partition { |text| set?(text) }
      return "\"#{name}\" has more than one value for a set (#{quoted(sets)})" if sets.size > 1
      return "\"#{name}\" offers fewer than two figures or versions#{' beside the set' if sets.any?}" if single.size < 2

      single.each do |text|
        reading = @reader.call(text)
        return "\"#{text}\" (#{name}) is itself an edition of the shop" if reading.edition && !reading.edition.match?(VariantProposal::LETTER)
        return "\"#{text}\" (#{name}) is a colour of the shop" if reading.color
        return "\"#{text}\" (#{name}) itself says how rich a version is" if self.class.words(text).intersect?(VariantProposal::SCOPE_WORDS + NOUNS)
      end
      return nil if FIGURES.include?(Names.slug(name))

      unknown = single.reject { |text| letter(text) || titled?(text) }
      return nil if unknown.empty?

      "nothing shows that #{quoted(unknown)} (#{name}) #{unknown.one? ? 'is one of several figures or versions' : 'are figures or versions'} of equal standing: " \
        "no letter, not in the listing's title, and the option is not called Figure or Character"
    end

    # Every word of the value stands in the listing's title, in its order
    # and side by side, and one of them is a word of letters.
    def titled?(text)
      words = self.class.words(text)
      words.any? { |word| word.match?(/[a-z]{2}/) } && @title.each_cons(words.size).any?(words)
    end
  end
end
