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
  #   one set of them. A value is one of them only where it is a letter or
  #   recognisably a name: what is not is a person's by default (second
  #   review of #116), since no list of words that are no name is complete.
  #
  #   pair = Imports::VariantPair.new(options: { "DLC" => [ "No", "Extra bust" ], "Version" => [ "A", "B", "Both" ] }, title: "…", values: values)
  #   pair.read?                     # => true
  #   pair.tier                      # => "DLC"
  #   pair.tier_of("Extra bust")     # => "Exclusive"
  #   pair.with_extra                # => "Extra bust"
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
    # The value without the extra: the word alone, or with a noun and
    # nothing else, before it ("No DLC") or after it ("DLC: No", "Bonus:
    # none"); and a noun before NOT_INCLUDED ("DLC not included"). A
    # negation in any other place is not read.
    ABSENT = %w[no none without].freeze
    NOT_INCLUDED = %w[not included].freeze
    NEGATIONS = (ABSENT + %w[not]).freeze
    # "DLC only", "DLC alone", "DLC purchased separately" are the extra by
    # itself, not a version with it: no pair.
    ONLY = %w[only alone separate separately just].freeze
    # Words of the sale and the stock, and of a size: a value with one
    # names neither a version with an extra nor a figure ("DLC sold out",
    # "Free DLC", "Extra large", "Yoo Joonghyuk - Pre-order").
    SALE = %w[sold out stock order preorder pre available unavailable free sale discount early bird purchased].freeze
    SIZES = %w[size small large big mini medium].freeze
    # The supplier's words for kinds, parts and states of a product: a
    # value of the which-one option with one is no name of a figure
    # ("Statue" / "Bust", "Painted" / "Unpainted kit", "Battle damage",
    # "Random"). With the words of the shop's own editions and colours they
    # are the trade's vocabulary. Closed, each with an example in the spec;
    # a word that is missing here leaves a value a name, so that the list
    # is the second guard and never the only one (NAME, the shop's words).
    TRADE = %w[
      statue bust busts head heads body hair face base bases stand kit kits part parts painted unpainted prototype diorama half random
      damage damaged battle special clothes outfit uniform swimsuit armor armour weapon sword effect effects led lights lighting cast off nude naked nsfw sfw
    ].freeze
    # An option so named says how large a version is, never which one.
    NOT_WHICH = %w[size sizes scale height].freeze
    # Bare letters that may be sizes, where the option is not called
    # Figure or Character: "M" / "L" asks nobody to create "Regular M".
    SIZE_LETTERS = %w[S M L].freeze
    # A word of a name: letters, with a full stop, a hyphen or an apostrophe
    # inside or behind them ("C.C.", "K-On", "Mr."). A bracket or any other
    # sign is no part of a name code is sure of; a number only where the
    # listing's title has the value with it ("Android 18").
    NAME = /\A\p{L}[\p{L}.'’-]*\z/
    NUMBERED = /\A[\p{L}\d][\p{L}\d.'’-]*\z/
    # "2 in 1", "2-in-1", "3in1": so many of the other values in one.
    IN_ONE = /(?<![[:alnum:]])(\d+)[\s-]*in[\s-]*1(?![[:alnum:]])/i
    # The value with it: a noun first ("Extra … bust"), WITH and a noun
    # ("With DLC"), or YES alone.
    WITH = "with".freeze
    YES = "yes".freeze
    # An option so named offers figures of equal standing, whatever they are called.
    FIGURES = %w[figure figures character characters].freeze
    # A set of the other values consists of these words (those of
    # VariantProposal::SET), the names and the letters of the other values,
    # the glue between them, and nothing else.
    SET_WORDS = %w[set combo bundle both].freeze
    GLUE = %w[and of the x full].freeze
    # How many values a word of a set speaks of.
    COUNTS = { "both" => 2, "two" => 2, "2" => 2, "three" => 3, "3" => 3 }.freeze
    # What joins names: "A+B", "Kim & Yoo", "Kim, Yoo", "Luffy and Zoro", "A / B", "A x B".
    JOIN = /[&+,\/×]|\s(?:and|x)\s/i
    # Words for several figures together that are no word of a set here: a
    # value with one is a person's to read ("All", "Duo", "Double Pack").
    GROUP = %w[
      all duo trio pair pack double triple twin twins couple together team group full complete whole figures characters statues pieces pcs everything collection ensemble
    ].freeze
    # The supplier's label before a name: "A: Kim", "B) Yoo", "C - Third",
    # "D. Fourth". After a full stop or a hyphen a space must follow: "C.C."
    # and "D.Va" are names.
    LABEL = /\A([A-Za-z])\s*(?:[:)]\s*|[.\-–—]\s+)(?=\S)/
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

    # with_extra: the value of the tier option with the extra, in the supplier's
    # words ("Extra Kim Dokja Bust"), where that option offers an extra
    # that is there or not; nil where it words the tiers itself.
    attr_reader :tier, :which, :refusal, :why, :with_extra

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
    def set?(text) = @sets.to_a.include?(text.to_s)

    # The letter a value of the which-one option states itself: the value is
    # a letter after the filler words ("A", "Version B"), or begins with the
    # supplier's label ("A: Kim Dokja").
    def letter(text) = part(text).letter

    # One option says how rich a version is, and the other offers figures
    # or versions but for a value that is not read (a set that is none, a
    # word for several figures, a letter beside names): the reason is worth
    # a person's reading wherever the listing waits for its variants. Not
    # where the other option's values are entries of the shop, or nothing
    # shows them to be figures: such a listing waits for other reasons.
    def near? = @near == true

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
      @with_extra = @tiers.to_h.key(PRESENT_TIER) unless worded(values_of(@tier))
    end

    def refuse(names, why)
      @sets = nil
      @why = why
      @refusal = self.class.not_combined(names, why)
      nil
    end

    def quoted(names) = names.map { |name| "\"#{name}\"" }.to_sentence

    def no_tier
      name, texts = @options.detect { |option, values| extra_words?(option, values) }
      return half_worded || "neither says how rich a version is (#{RICHNESS})" unless name
      return "\"#{name}\" offers an extra in #{texts.size} #{'choice'.pluralize(texts.size)}, and the rule reads exactly two, one with it and one without" unless texts.size == 2

      "\"#{name}\" offers an extra, but its two values (#{quoted(texts)}) are not read as one with it and one without"
    end

    # Every value is Regular, Deluxe or Exclusive as code reads it (a
    # spelling, a supplier's letter before it), at least two, all different.
    def worded(texts)
      read = tiers_read(texts)
      texts.zip(read) if texts.size >= 2 && read.all? && read.uniq.size == read.size
    end

    def tiers_read(texts) = texts.map { |text| TIERS.detect { |tier| Shopify::References.key(tier) == Shopify::References.key(@reader.call(text).edition) } }

    # An option that words a tier for some of its values and not for all,
    # or the same tier twice: what is true of it, for the reason.
    def half_worded
      name, texts = @options.detect { |_option, values| tiers_read(values).any? }
      return nil unless name

      read = texts.zip(tiers_read(texts))
      unread = read.select { |_text, tier| tier.nil? }.map(&:first)
      return "\"#{name}\" says how rich a version is, but #{quoted(unread)} #{unread.one? ? 'is' : 'are'} not read as Regular, Deluxe or Exclusive" if unread.any?

      "\"#{name}\" says how rich a version is, but two of its values (#{quoted(texts)}) are read as the same" if read.map(&:last).uniq.size < read.size
    end

    # Exactly two values, one without the extra and one with it. A bare
    # "No", "None", "Without" or "Yes" counts only where the option's name
    # is a noun of the extra, or the other value names one.
    def extra(name, texts)
      return nil unless texts.size == 2
      # A number or a bracket says something code does not read ("DLC head (replaces the head)").
      return nil if texts.any? { |text| text.match?(/[\d(\[（【]/) }

      words = texts.map { |text| self.class.words(text) }
      named = noun?(self.class.words(name)) || words.any? { |list| list.intersect?(NOUNS) }
      kinds = words.map { |list| kind(list, named) }
      texts.zip(kinds.map { |kind| kind == :absent ? ABSENT_TIER : PRESENT_TIER }) if kinds.tally == { absent: 1, present: 1 }
    end

    def kind(words, named)
      return nil if words.intersect?(ONLY + SALE + SIZES)
      return absent(words, named) if words.intersect?(NEGATIONS)
      return (:present if named) if words == [ YES ]

      :present if NOUNS.include?(words.first) || (words.first == WITH && NOUNS.include?(words.second))
    end

    # The forms that say the extra is not there, and no other.
    def absent(words, named)
      return (:absent if named) if words.one? && ABSENT.include?(words.first)
      return :absent if words.size == 2 && (words - ABSENT).one? && (words - NOUNS).one?

      :absent if NOUNS.include?(words.first) && words.drop(1) == NOT_INCLUDED
    end

    # The option's name is a noun of the extra: "DLC", "Bonus", "Add-on".
    def noun?(words) = words.one? && NOUNS.include?(words.first)

    # An option that speaks of an extra, in whatever number of choices.
    def extra_words?(name, texts)
      noun?(self.class.words(name)) || texts.any? { |text| kind(self.class.words(text), false) }
    end

    # A value of the which-one option: its letter (the value is one, or
    # the supplier's label states it) and the words of its name after it.
    # count: the number of "N in 1", which is no part of the name. body:
    # the value without the supplier's label, as written.
    Part = Data.define(:text, :letter, :name, :count, :body) do
      def bare? = name.empty? && !letter.nil? && count.nil?
    end
    private_constant :Part

    def part(text)
      text = text.to_s
      bare = Shopify::References.key(text.gsub(VariantReading::FILLER, " ")).to_s
      return Part.new(text: text, letter: bare.upcase, name: [], count: nil, body: "") if bare.match?(/\A[a-z]\z/)

      label = text[LABEL, 1]
      body = label ? text.sub(LABEL, "") : text
      Part.new(text: text, letter: label&.upcase, name: self.class.words(body.sub(IN_ONE, " ")), count: body[IN_ONE, 1]&.to_i, body: body)
    end

    # A value that joins names, has a word of a set or says "N in 1": the
    # set of the others, or a fault.
    def set_like?(part) = !part.count.nil? || part.text.match?(JOIN) || part.name.intersect?(SET_WORDS)

    # Why the other option does not offer one of several, or nil: an
    # option that is not called for a size; at least two values that are no
    # set and at most one set; a set that consists of set words or "N in
    # 1", the names and letters of all the others and glue, and nothing
    # else; no value code reads as a written-out edition or a colour of the
    # shop; none with a word of a tier, of an extra or of a group, and none
    # that names another value and adds to it; every value that is no
    # letter recognisably a name (words of letters, a number only with the
    # title, no word of the trade or of the shop's editions and colours);
    # letters stated by all or by none, each another, and not S, M and L
    # alone; no value the title does not name beside two or more that it
    # names; and for every value that is no set, evidence that it names one
    # of several.
    def which_fault(name, texts)
      parts = texts.map { |text| part(text) }
      sets, single = parts.partition { |one| set_like?(one) }
      if NOT_WHICH.include?(Names.slug(name))
        @near = true
        return "\"#{name}\" says how large a version is, not which figure or version it is"
      end
      return "\"#{name}\" offers fewer than two figures or versions#{' beside the set' if sets.any?}" if single.size < 2

      fault = single.filter_map { |one| entry_fault(name, one) }.first
      return fault if fault

      fault = sets.filter_map { |set| set_fault(name, set, single) }.first ||
              single.filter_map { |one| figure_fault(name, one, single) }.first || letters_fault(name, single) || title_fault(name, single)
      fault ||= "\"#{name}\" has more than one value for a set (#{quoted(sets.map(&:text))})" if sets.size > 1
      @near = fault.present?
      return fault if fault

      @sets = sets.map(&:text)
      return nil if FIGURES.include?(Names.slug(name))

      unknown = single.reject { |one| one.letter || titled?(one.name) }.map(&:text)
      return nil if unknown.empty?

      "nothing shows that #{quoted(unknown)} (#{name}) #{unknown.one? ? 'is one of several figures or versions' : 'are figures or versions'} of equal standing: " \
        "no letter, not in the listing's title, and the option is not called Figure or Character"
    end

    # Why a value that joins names or has a set word is not the set of the
    # other values, or nil.
    def set_fault(name, set, single)
      words = set.name.dup
      named = single.sort_by { |one| -one.name.size }.select { |one| one.name.any? && cut(words, one.name) }
      named += single.select { |one| one.letter && cut(words, [ one.letter.downcase ]) }
      left = words.compact - SET_WORDS - GLUE - COUNTS.keys
      called = "\"#{set.text}\" (#{name})"
      return "#{called} is not read as the set of the other values: #{quoted(left)} #{left.one? ? 'is' : 'are'} neither one of them nor a word for a set" if left.any?
      return "#{called} names only some of the other values" if named.any? && named.uniq.size < single.size
      return "#{called} joins values, but names none of the others" if named.empty? && !set.name.intersect?(SET_WORDS) && set.count.nil?

      count = [ set.count, *set.name.map { |word| COUNTS[word] } ].compact.find { |number| number != single.size }
      "#{called} speaks of #{count}, and #{single.size} other values are offered" if count
    end

    # Takes the words out of the list where they stand side by side.
    def cut(words, wanted)
      at = (0..words.size - wanted.size).find { |index| words[index, wanted.size] == wanted } or return false
      wanted.size.times { |offset| words[at + offset] = nil }
      true
    end

    # A value that is an entry of the shop, or a tier itself: the option
    # says something else than which one.
    def entry_fault(name, one)
      called = "\"#{one.text}\" (#{name})"
      reading = @reader.call(one.text)
      return "#{called} is itself an edition of the shop" if reading.edition && !reading.edition.match?(VariantProposal::LETTER)
      return "#{called} is a colour of the shop" if reading.color

      "#{called} itself says how rich a version is" if self.class.words(one.text).intersect?(VariantProposal::SCOPE_WORDS + NOUNS)
    end

    # A value that is more, or less, than one figure.
    def figure_fault(name, one, single)
      called = "\"#{one.text}\" (#{name})"
      words = self.class.words(one.text)
      return "#{called} says what it comes with or without, which is not read here" if words.intersect?(NEGATIONS + ONLY + [ WITH, YES ])
      return "#{called} may be several figures together, and is no word for the set that is read here" if words.intersect?(GROUP)

      inside = single.detect { |other| other != one && other.name.any? && one.name.each_cons(other.name.size).any?(other.name) }
      return "#{called} and \"#{inside.text}\" are the same name" if inside && inside.name == one.name

      return "#{called} names \"#{inside.text}\", another value, and adds to it" if inside
      return "#{called} is not read as the name of a figure: it has a number, a bracket or another sign" unless name_shaped?(one)

      word = (words & (TRADE + SALE + SIZES)).first
      return "#{called} is not read as the name of a figure: \"#{word}\" is a word for a kind, a part or a state of a product, or for its sale" if word

      word = (words & shop_words).first
      "#{called} is not read as the name of a figure: \"#{word}\" is a word of the shop's editions or colours" if word
    end

    # Every word of the value is one of a name; or of a name or a number,
    # where the listing's title has the value whole.
    def name_shaped?(one)
      tokens = one.body.split
      tokens.all? { |token| token.match?(NAME) } || (tokens.all? { |token| token.match?(NUMBERED) } && titled?(one.name))
    end

    # Every word of three letters or more in the shop's editions and
    # colours, the glue aside: none is part of a figure's name here.
    def shop_words
      @shop_words ||= %w[edition color].flat_map { |kind| @values.names(kind) }.flat_map { |entry| self.class.words(entry) }.select { |word| word.match?(/\A[a-z]{3,}\z/) } - GLUE
    end

    # Letters are stated by every value or by none, and no two alike: a
    # single letter beside names may be a name itself ("L").
    def letters_fault(name, single)
      stated, plain = single.partition(&:letter)
      return nil if stated.empty?
      if plain.any?
        return "#{quoted(stated.map(&:text))} (#{name}) #{stated.one? ? 'is or begins' : 'are or begin'} with a single letter and #{quoted(plain.map(&:text))} " \
               "#{plain.one? ? 'does' : 'do'} not: whether that is the supplier's lettering or part of a name cannot be told"
      end

      twice = stated.group_by(&:letter).values.detect { |same| same.size > 1 }
      return "#{quoted(twice.map(&:text))} (#{name}) state the same letter" if twice

      sizes = stated.all?(&:bare?) && (stated.map(&:letter) - SIZE_LETTERS).empty? && !FIGURES.include?(Names.slug(name))
      "#{quoted(stated.map(&:text))} (#{name}) may be sizes, and are not read as the supplier's letters for versions" if sizes
    end

    # The title names two of the values or more, and not another: that one
    # may be a word for several of them together that no list here has
    # ("Completo"), and nothing tells it from one more figure.
    def title_fault(name, single)
      named, unnamed = single.reject(&:letter).partition { |one| titled?(one.name) }
      return nil unless named.size >= 2 && unnamed.any?

      "the listing's title names #{quoted(named.map(&:text))} and not #{quoted(unnamed.map(&:text))} (#{name}): " \
        "whether #{unnamed.one? ? 'that is' : 'those are'} one more figure or several of them together cannot be told"
    end

    # Every word of the value stands in the listing's title, in its order
    # and side by side, and one of them is a word of letters.
    def titled?(words)
      words.any? { |word| word.match?(/[a-z]{2}/) } && @title.each_cons(words.size).any?(words)
    end
  end
end
