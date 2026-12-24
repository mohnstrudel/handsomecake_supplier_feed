module Imports
  # What the letters of a product's variants stand for, as the description
  # says it (owner, 2026-12-23, #117: "Ja, bitte bei A/B/C immer in der
  # Beschreibung dazu schreiben, um wen es sich handelt"; docs/IMPORT.md,
  # "What the letters stand for"): one line per letter, "A: Kim Dokja",
  # also where several variants share it ("Regular A" and "Exclusive A"),
  # written by code, from the supplier's words wherever there are some.
  #
  #   rule = Imports::VersionLines.new(variants: [ Variant.new(variant_key: "a", edition: "A", options: { "Version" => "A: Tokomaki" }), … ], description: cut)
  #   rule.letters  # => ["A", "B"]
  #   rule.option   # => "Version"
  #   rule.lines    # => [ Line(label: "A", text: "Tokomaki", source: "option", origin: "supplier", …), … ]
  #   rule.missing  # => []
  #
  # Pure: it reads the rows it is given, writes nothing and asks nobody.
  # Imports::Steps::ExplainVersions writes the lines, and .shown is the one
  # reader of what the shop gets.
  #
  # A line's text, from the first source that gives one:
  # 1. the option value's own words, without the supplier's letter and the
  #    filler words, spelled as the supplier wrote them: "A: Tokomaki" is
  #    "Tokomaki", "Version A - Red dress" is "Red dress", "B (with LED)"
  #    is "with LED";
  # 2. a line of the supplier's description labelled with the letter, as
  #    code cuts and reads it (Imports::ListingDescription), where the
  #    option value itself states that letter and exactly one text follows
  #    the label: whole, never shortened;
  # 3. what the photos show, a model's words that passed every check of
  #    code (Ai::Tasks::DescribeVersions; owner, 2026-12-23): not read here.
  #    This rule says which versions are asked about (#versions, #asks?),
  #    and the step fills the letters its own words leave open;
  # 4. none: no line. A name is never invented.
  # A set gets a line of its own where code knows its members: "Combo: A
  # and B".
  #
  # And beside them what an "Exclusive" adds that comes from an extra
  # (owner, 2026-12-23, #117 on question 1 of #116: "Exclusive: Extra Kim
  # Dokja Bust"): the supplier's own words for that extra, only where the
  # pair rule made the edition from them (#extra), and only where the words
  # surely name a thing (#names_extra?). Else no line, and the step notes
  # it, as for a letter ("Yes", "With DLC", "Extra fee").
  #
  # Where two options of the listing are a tier and a which-one (#116;
  # Imports::VariantPair) and the which-one option tells the letters apart,
  # the set that rule reads is the set of every letter, however the
  # supplier words it ("Kim Dokja & Yoo Joonghyuk", "Set of two").
  #
  # A wrong line is worse than none: wherever something is in doubt (a
  # value that states another letter, a text that says nothing or is shop
  # talk, two letters with the same words, labelled lines that are no
  # versions, a set whose members are not named) there is no line, and the
  # step notes it.
  class VersionLines
    # Part of the step's input: raise it with every change of the rule.
    VERSION = "2026-12-24.4".freeze
    LIMIT = PreparedVersionLine::LIMIT
    # The label of a set's line.
    COMBO = "Combo".freeze
    # An edition that is a set of the others: the shop's "Combo" and what
    # is named after it ("Combo (both)", "Combo (Exclusive)"), and the set
    # of a richer tier as the shop has it ("Exclusive Combo", "Deluxe
    # Combo"; #116, VariantPair.names).
    SET = /\A(?:(?:#{[ ShopValues::DELUXE_EDITION, ShopValues::EXCLUSIVE_EDITION ].map { |tier| Regexp.escape(tier) }.join('|')})\s+)?combo\b/i
    # The label of the line that says what an "Exclusive" adds.
    EXCLUSIVE = ShopValues::EXCLUSIVE_EDITION
    # An edition of that tier: alone, with a letter ("Exclusive A"), or its
    # set ("Exclusive Combo", "Combo (Exclusive)").
    EXCLUSIVE_TIER = /\A(?:#{Regexp.escape(EXCLUSIVE)}\b|combo\s*\(#{Regexp.escape(EXCLUSIVE)}\))/i
    # The things an extra can be: the words for it end with one ("Extra Kim
    # Dokja Bust", "Bonus head and sword"). A closed list, each with an
    # example in the spec; a word that is missing here costs a line, which
    # the step then notes, and never publishes a wrong one. Not in it, as
    # they name nothing: item, gift, part, content, set, pack, accessories.
    THINGS = %w[
      statue figure figurine chibi bust busts head heads headsculpt sculpt sculpts body bodies face faces faceplate faceplates hand hands arm arms leg legs hair wig
      base bases stand stands pedestal platform backdrop background diorama throne weapon weapons sword swords blade blades katana dagger spear axe scythe bow gun guns rifle staff shield
      cape capes cloak coat jacket robe scarf mask masks helmet helmets hat crown glasses horns wing wings tail tails armor armour outfit outfits clothes dress skirt kimono uniform swimsuit bikini
      effect effects flame flames aura light lights lighting lamp led print prints poster posters card cards plaque nameplate badge keychain sticker stickers artbook
    ].freeze
    # Words of the trade: a text with one of them anywhere says something
    # of the sale, the price or the listing, or leaves open what the extra
    # is, also where it ends with a thing ("Fee for the bust", "Random
    # head"). Beside SHOP_TALK and the cut, which hold for every line. A
    # closed list, each with an example in the spec.
    TRADE_TALK = %w[
      fee fees charge charges charged surcharge pay paid buy buyer buyers order orders ordered purchase purchased purchases customer customers worth value valued
      usd dollar dollars eur euro euros gbp pound pounds cny rmb yuan jpy yen tba tbd tbc announced announcement soon coming later unknown random mystery surprise blind
      for from if when every each any all our your you while supplies supply last lasts quantities first contact ask details please read see description page picture pictures photo photos image images link
    ].freeze
    # A letter of another script: words code does not read.
    FOREIGN = /[\p{L}&&[^\p{Latin}]]/
    # A set's value that names its members, between them: "A+B", "A & B",
    # "A and B", "A, B and C".
    BETWEEN = /\s*(?:\+|&|,|\band\b)\s*/i
    # The words of a set's value beside its members: "A+B set", "Combo
    # (A+B)", "Bundle: A and B".
    SET_WORDS = /\b(?:combo|set|bundle|both|pack)\b|[()\[\]:]/i
    # A value that is nothing but a set word, which names no member: a
    # closed list, each with an example in the spec.
    BARE_SET = /\A(?:combo(?:\sset)?|(?:full\s)?set|both|bundle)\z/i
    # The word that joins the members of a set, by language: code's, never
    # a translation.
    JOINS = { "en" => "and", "de" => "und", "fr" => "et" }.freeze

    # The forms in which an option value states its letter beside its
    # words, after the label forms of a line of the description
    # (ListingDescription::LABEL_FORMS). Each has an example in the spec.
    # "B version with LED": the letter before a filler word and more.
    BEFORE_FILLER = /\A(?<letter>[A-Za-z])\s+#{VariantReading::FILLER}\s*(?<rest>\S.*)?\z/
    # "B (with LED)": the letter, and in the brackets what it stands for.
    BRACKETED = /\A(?<letter>[A-Za-z])\s*\((?<rest>[^()]+)\)\z/
    # "Tokomaki (B)": the words, and in the brackets their letter.
    IN_BRACKETS = /\A(?<rest>.*\S)\s*\((?<letter>[A-Za-z])\)\z/
    # "(B) Tokomaki", "[B] Tokomaki", "【B】Tokomaki": the letter in brackets first.
    WRAPPED = /\A[(\[【（「](?<letter>[A-Za-z])[)\]】）」]\s*[:：.\-–—]?\s*(?<rest>\S.*)?\z/
    # "B：Tokomaki", "B_Tokomaki": a separator the label forms do not know.
    WIDE = /\A(?<letter>[A-Za-z])\s*[：_]\s*(?<rest>\S.*)?\z/
    # "B with LED", "B Tokomaki": a capital letter alone before the words.
    LEADING = /\A(?<letter>[A-Z])\s+(?<rest>\S.*)\z/
    # "Type B", "Tokomaki B": a capital letter alone behind the words.
    TRAILING = /\A(?<rest>.*\S)\s+(?<letter>[A-Z])\z/
    FORMS = [ *ListingDescription::LABEL_FORMS, BEFORE_FILLER, BRACKETED, IN_BRACKETS, WRAPPED, WIDE, LEADING, TRAILING ].freeze
    # A capital letter that stands alone anywhere in a value, in a form
    # that is not taken apart: "Type-B", "Type B: Yoo", "Yoo (Ver. B)".
    # Not before an apostrophe and a letter: "D'Artagnan" is one word.
    ALONE = /(?<![[:alnum:]])[A-Z](?![[:alnum:]]|['’]\p{L})/
    # "Monkey D. Luffy": a capital with a full stop between two words may
    # be the initial of a name.
    INITIAL = /(?<before>\p{L}+)\s[A-Z]\.\s(?<after>\p{L}{2,})/

    # What is left at the edges once a letter and the filler words are
    # gone. A colon at the end stays: a text that ends in one announces
    # something and names nothing (OPEN).
    EDGES = /\A[\s:：,;|\/\-–—_]+|[\s,;|\/\-–—_]+\z/
    # A text says something only with a word of two letters: a letter or a
    # number alone is no name.
    WORD = /\p{L}{2}/
    # Words that say nothing of a version by themselves: "No", "Yes",
    # "Type", "With". A closed list, each with an example in the spec; a
    # text with another word beside them stands ("with LED", "Dr. No").
    EMPTY = %r{\b(?:yes|no|none|n/a|type|style|option|model|variant|choice|kind|with|without|and|or|the|only)\b}i
    # A text that goes on from another letter ("and B share the same
    # head"), or announces something and names nothing ("includes:").
    OPEN = /\A(?:and|or|plus|&|\+|,|\/)(?![[:alnum:]])|[:：]\z/i
    # What is said about the shop, the sale or the listing and never about
    # a version: a closed list of phrases, matched whole, each with an
    # example in the spec. Bonus, exclusive and order alone are not in it:
    # "Bonus head", "Order of the Phoenix".
    SHOP_TALK = /
      \b(?:
        pre-?orders? | buy\snow | order\snow | add\sto\scart | in\sstock | out\sof\sstock | on\ssale | for\ssale | sale | discount | coupon |
        free\sgift | early\sbird | limited | (?:shop|store|web|online|event|convention)\sexclusive
      )\b
    /xi
    # A web address.
    ADDRESS = %r{\bwww\.|https?:|\b[\w-]+\.(?:com|net|org|shop|store|cn|jp)\b}i
    # A number of pieces: "100pcs", "2 pieces", "x 300", "1 of 500".
    QUANTITY = /\b\d+\s*(?:pcs?|pieces?|units?|sets?)\b|\bx\s?\d{2,}\b|\b\d+\s*of\s*\d+\b/i
    # A scale: "1/6", "1:4", "1/6 scale". The word alone is none ("Dragon
    # scale armour").
    SCALE = %r{\b1\s*[/:]\s*\d{1,2}\b}
    NO_VERSION = [ SHOP_TALK, ADDRESS, QUANTITY, SCALE ].freeze

    # One active variant: the key of its listing's variant, the edition it
    # holds and the supplier's option values of its listing's variant,
    # { name => text }, each without a scale it states. origin: the
    # edition's (PreparedFields).
    Variant = Data.define(:variant_key, :edition, :options, :origin) do
      def initialize(variant_key:, edition:, options:, origin: nil) = super
    end
    # label: what the line explains. origin: of the prepared text
    # (PreparedFields). details: the option, the value and the lines read.
    Line = Data.define(:label, :text, :source, :origin, :details)
    # A lettered version as the photos are asked about it: its letter, and
    # the supplier's value of the option that tells the letters apart.
    Version = Data.define(:label, :value)

    class << self
      # The rule for a prepared product, from the rows as they are: its
      # active variants with the option values of their listing's variant,
      # each without a scale of the form 1:N it states (an option that is
      # nothing but a scale tells no letters apart); the option values of
      # every variant the listing has, also one the import leaves out; the
      # listing's description as code cuts it; the supplier's own names,
      # which no line carries; and, for a product with a lettered variant,
      # the listing's two options where they are a tier and a which-one
      # (#116). values: the shop's entries that reading needs
      # (Imports::ShopValues), for a caller that reads many products.
      def for(prepared, product = prepared.supplier_product, values: nil)
        listed = product.variants.index_by(&:variant_key)
        variants = prepared.active_variants.map do |variant|
          Variant.new(variant_key: variant.variant_key, edition: variant.edition, options: listed[variant.variant_key] ? options_of(listed[variant.variant_key]) : {}, origin: variant.origin_of("edition"))
        end
        supplier = product.supplier
        new(variants: variants, description: ListingDescription.for(product), offered: product.variants.map { |variant| options_of(variant) },
            supplier: [ supplier&.name, supplier&.slug ], pair: (pair_of(product, values || ShopValues.new) if variants.any? { |variant| letter_of(variant.edition) }))
      end

      # The letter an edition is or carries: "A" of "A", of "Regular A" and
      # of "Exclusive A" (VariantProposal::LETTER, LETTERED).
      def letter_of(edition)
        text = edition.to_s
        text.match?(VariantProposal::LETTER) ? text : text[VariantProposal::LETTERED, :letter]
      end

      def set?(edition) = edition.to_s.match?(SET)
      def exclusive?(edition) = edition.to_s.match?(EXCLUSIVE_TIER)

      # The letter an option value states and the words it has beside it, or
      # nil where it states none: in one of FORMS, or bare ("A", "Version B").
      def stated(value)
        match = FORMS.lazy.filter_map { |form| value.match(form) }.first
        return [ match[:letter].upcase, match[:rest] ] if match

        bare = ListingDescription.letter_of(value)
        [ bare, nil ] if bare
      end

      # Every letter an option value may state: the one of its form, and
      # each capital that stands alone in it. The one list for the lines and
      # for the letters code gives, which must not differ from one of them
      # (Imports::VariantProposal, check 10; #116). An initial counts for
      # the letters code gives, unless the listing's title has the name
      # with it; for a line it does not (#without_initials).
      def letters_in(value)
        value = value.to_s.squish
        [ stated(value)&.first, *value.scan(ALONE) ].compact.uniq
      end

      # The value without the initials of names, or without those the block
      # says are one: "Monkey D. Luffy" -> "Monkey Luffy".
      def without_initials(value)
        value.to_s.squish.gsub(INITIAL) { |found| !block_given? || yield(found) ? "#{$~[:before]} #{$~[:after]}" : found }
      end

      # The labels a product's lines are shown for, in their order: the
      # letters its editions hold, then the set where it has one, then
      # "Exclusive" where a letter or the set stands with that tier
      # ("Exclusive A", "Exclusive Combo"). Without a letter there is
      # nothing to explain, and no label.
      def labels(editions)
        letters = editions.filter_map { |edition| letter_of(edition) }.uniq.sort
        return [] if letters.empty?

        [ *letters, (COMBO if editions.any? { |edition| set?(edition) }), (EXCLUSIVE if editions.any? { |edition| exclusive?(edition) && (letter_of(edition) || set?(edition)) }) ].compact
      end

      # The variants a label is on, by the keys of their listing's variants:
      # what the label stood for when a person wrote its line. variants:
      # anything with an edition and a variant_key.
      def holders(variants, label)
        on = { COMBO => method(:set?), EXCLUSIVE => method(:exclusive?) }.fetch(label) { ->(edition) { letter_of(edition) == label } }
        variants.select { |variant| on.call(variant.edition) }.map(&:variant_key).sort
      end

      # Whether a person's line was written when its label was on other
      # variants than now (the editions were swapped, a version came or
      # went): nothing says the words still fit. It stays in its row and is
      # not sent until a person saves it again or hands it back.
      def outdated?(row, variants)
        return false unless row.locked?("text")

        was = row.details.to_h["held_by"]
        was.present? && was != holders(variants, row.label)
      end

      # "A and B", "A, B and C", with the language's own word.
      def sentence(members, language = "en")
        join = " #{JOINS.fetch(language.to_s, JOINS.fetch('en'))} "
        members.to_sentence(words_connector: ", ", two_words_connector: join, last_word_connector: join)
      end

      # The lines the shop gets in a language, [[label, text], …] in the
      # order of the labels: the rows (PreparedVersionLine) of the labels
      # the variants hold that have a text. A row of another label is kept
      # and not shown, and so is a person's line whose label moved to other
      # variants. In another language than English its translation, where
      # one of this very text is there; else the members of a set are joined
      # by the language's word unless a person wrote the line, and every
      # other text is the English one: a name, or words nothing translated.
      def shown(rows, variants, language: "en")
        in_use(rows, variants).map { |row| [ row.label, in_language(row, language) ] }
      end

      def in_language(row, language)
        row.translation(language) || (sentence(row.details["members"], language) if joined?(row)) || row.text
      end

      # The lines in use that are words, [[label, text], …]: what the
      # description's translation is asked with. Not a name
      # (Imports::LineNames), which stays as it is in every language, and
      # not the letters of a set, which code joins. rows: as for .shown.
      def translatable(rows, variants, names)
        in_use(rows, variants).reject { |row| joined?(row) || names.name?(row.text) }.map { |row| [ row.label, row.text ] }
      end

      private

      def in_use(rows, variants)
        by_label = rows.index_by(&:label)
        labels(variants.map(&:edition)).filter_map { |label| by_label[label] }.reject { |row| row.text.blank? || outdated?(row, variants) }
      end

      def joined?(row) = row.source == "letters" && !row.locked?("text") && row.details.to_h["members"].present?

      def options_of(variant) = VariantProposal.options_of(variant).to_h { |name, text| [ name, VariantReading.scale(text).last.to_s.squish ] }.compact_blank

      # The listing's two options as the words read them (VariantPair), or
      # nil: from the supplier's variants, the listing's title and the
      # shop's entries, whatever the prepared variants hold.
      def pair_of(product, values)
        VariantProposal.new(values: values, listed: product.variants.to_a, prepared: [], title: product.original_title).word_pair
      end
    end

    # variants: the product's active variants (Variant). description: the
    # supplier's description as code cuts it (Imports::ListingDescription).
    # offered: the option values of every variant of the listing,
    # [{ name => text }, …]; the active variants' where none are given.
    # supplier: the supplier's names, which a line never carries. pair: the
    # listing's two options as a tier and a which-one (Imports::VariantPair,
    # read), or nil.
    def initialize(variants:, description:, offered: nil, supplier: [], pair: nil)
      @variants = variants
      @description = description
      @offered = offered || variants.map(&:options)
      @supplier = supplier.filter_map { |name| name.to_s.squish.downcase.presence }
      @pair = pair
    end

    # Whether the option that tells the letters apart is the which-one
    # option of two that are put together (#116): that rule then says which
    # of its values is the set of the others.
    def paired? = !@pair.nil? && !option.nil? && @pair.which == option

    # What the rule reads of the pair, for the step's input: the values of
    # the sets that are the pair's set of the other values. nil where the
    # letters are not told apart by a pair's option, or no set is the pair's.
    def pair_sets
      return nil unless paired?

      sets.map { |variant| variant.options[option].to_s.squish }.uniq.select { |value| @pair.set?(value) }.sort.presence
    end

    # The variants that hold a letter or are a set: what the rule reads of
    # the variants, for the step's input.
    def labelled = @variants.select { |variant| self.class.letter_of(variant.edition) || self.class.set?(variant.edition) }

    # The letters the variants hold, sorted.
    def letters = @letters ||= @variants.filter_map { |variant| self.class.letter_of(variant.edition) }.uniq.sort

    def labels = self.class.labels(@variants.map(&:edition))

    # The option that tells the letters apart: the one option where every
    # letter has one value and no two letters share one. nil where no
    # option does, or more than one.
    def option
      return @option if defined?(@option)

      names = lettered.flat_map { |variant| variant.options.keys }.uniq.sort
      telling = names.select do |name|
        values = letters.map { |letter| values_of(name, letter) }
        values.all?(&:one?) && values.flatten.uniq.size == letters.size
      end
      @option = telling.one? ? telling.first : nil
    end

    # The value of the telling option a letter's variants have, { letter => text }.
    def values = @values ||= option ? letters.index_with { |letter| values_of(option, letter).first } : {}

    # Every value the listing offers of the telling option, the versions
    # the import leaves out included: what the rule reads of the listing
    # beyond the lettered variants, for the step's input.
    def offered = @offered_values ||= option ? @offered.filter_map { |options| options[option].to_s.squish.presence }.uniq.sort : []

    # What the lines labelled with each letter say in the cut description,
    # and every letter its lines are labelled with: what the rule reads of
    # it, for the step's input.
    def worded = letters.index_with { |letter| @description.worded(letter) }
    def labelled_letters = letters.any? ? @description.labels : []

    # The supplier's words for the extra the product's "Exclusive" editions
    # stand for, or nil: only where the listing's two options are an extra
    # that is there or not and a which-one (#116), an "Exclusive" of the
    # product is the one that rule made of them, and every "Exclusive" is a
    # variant with the extra. A person who put "Exclusive" on a variant
    # without it means something else by the word, and one who set every
    # edition writes the line where they want one.
    def extra
      return @extra if defined?(@extra)

      exclusive = @variants.select { |variant| self.class.exclusive?(variant.edition) }
      made = @pair&.with_extra && labels.include?(EXCLUSIVE) && exclusive.any? { |variant| variant.origin == "derived" }
      @extra = (@pair.with_extra if made && exclusive.all? { |variant| variant.options[@pair.tier].to_s.squish == @pair.with_extra.squish })
    end

    # A line per letter, the set's, and what an "Exclusive" adds. Two
    # letters with the same words are not told apart by them: neither gets a
    # line.
    def lines
      @lines ||= begin
        found = letters.filter_map { |letter| line(letter) }
        twice = found.group_by { |line| line.text.downcase }.select { |_text, same| same.size > 1 }.values.flatten
        [ *(found - twice), set_line, extra_line ].compact
      end
    end

    # The supplier's words for the extra where no line says what the
    # "Exclusive" adds: a person's to write.
    def unnamed_extra = (extra if lines.none? { |line| line.label == EXCLUSIVE })

    # The letters nothing says the meaning of.
    def missing = letters - lines.map(&:label)

    # The versions the photos would be asked about: every letter with its
    # value, also one that has a line, since what sets one version apart is
    # seen beside the others.
    def versions = values.map { |letter, value| Version.new(label: letter, value: value) }

    # Whether the photos are worth a question: one option tells two letters
    # or more apart, and one of the open letters is among them. open: the
    # letters without a line, those a person settled left out. Not where the
    # description speaks of one of them (#disputed), nor where a
    # value states another letter than its variants hold: a photo labelled
    # "A" would then show what the shop calls B.
    def asks?(open)
      open.any? && disputed(open).empty? && versions.size.between?(2, Ai::Prompts::VersionLines::MAX_VERSIONS) &&
        versions.all? { |version| (self.class.letters_in(self.class.without_initials(version.value)) - [ version.label ]).empty? }
    end

    # The open letters the description has labelled lines about that gave no
    # line: two texts for one letter, or one that may not stand. What the
    # photos say could contradict it, so they are not asked. Not where the
    # labelled lines list parts (#beyond): those are about no version.
    def disputed(open) = parts_listed? ? [] : (open & missing).select { |letter| @description.worded(letter).any?(&:present?) }

    # Whether the option offers these versions and sets of them alone, so
    # that a photo that does not show the one of two shows the other.
    def only_versions? = (offered - values.values - sets.map { |variant| variant.options[option].to_s.squish }).empty?

    # Whether a value has words of its own beside its letter.
    def worded?(value) = says_something?(bare_words(stated(value) ? stated(value).last : value).to_s)

    # Whether the labelled lines of the description run on past the letters
    # the listing knows: they list parts, and name no version (#beyond).
    def parts_listed? = beyond.any?

    # Whether a text may stand as a line: short; with a word that says
    # something; not the rest of a sentence about another letter and no
    # announcement; nothing about the shop, the sale or the supplier, no
    # web address, no number of pieces and no scale; and no line the cut
    # of the description would drop (a money amount by Ai::MoneyAmounts, a
    # currency word beside a number, a price, payment, shipping, stock, a
    # standing line of the supplier).
    def passes?(text)
      text.present? && text.size <= LIMIT && says_something?(text) && !text.match?(OPEN) && !no_version?(text) && !@description.cut?(text)
    end

    private

    def lettered = @lettered ||= @variants.select { |variant| self.class.letter_of(variant.edition) }
    def sets = @sets ||= @variants.select { |variant| self.class.set?(variant.edition) }

    def values_of(name, letter)
      lettered.select { |variant| self.class.letter_of(variant.edition) == letter }.map { |variant| variant.options[name].to_s.squish }.uniq.reject(&:empty?)
    end

    def says_something?(text) = text.gsub(EMPTY, " ").match?(WORD)

    def no_version?(text)
      plain = text.downcase
      NO_VERSION.any? { |pattern| text.match?(pattern) } || @supplier.any? { |name| plain.match?(/(?<![[:alnum:]])#{Regexp.escape(name)}(?![[:alnum:]])/) }
    end

    def line(letter)
      value = values[letter] or return nil
      details = { "option" => option, "value" => value }
      own = own_words(value, letter)
      return Line.new(label: letter, text: own, source: "option", origin: "supplier", details: details) if passes?(own)

      said = described(value, letter)
      return nil unless passes?(said) && !tier_word?(said)

      Line.new(label: letter, text: said, source: "description", origin: "supplier", details: details.merge("lines" => @description.labelled_lines(letter)))
    end

    # Where the letters are figures of a tier ("Regular A", "Exclusive A";
    # #116), none is explained by a line of the description with a tier's
    # word: "A: Regular version" is about the other option, whose label the
    # description shares. (The value of such a figure has no such word:
    # Imports::VariantPair takes none.)
    def tier_word?(text)
      lettered.any? { |variant| VariantPair.letter_of(variant.edition) } && VariantPair.words(text).intersect?(VariantProposal::SCOPE_WORDS)
    end

    # The value's own words. A value that states another letter than the
    # variant holds, in any of its forms, is not taken apart: nothing says
    # which of the two the words belong to. Nor is a value with a capital
    # that stands alone in a form code does not know ("Yoo (Ver. B)", "Type
    # B: Yoo"), whose letter it is or not. Nothing for a bare letter ("A",
    # "Version B").
    def own_words(value, letter)
      held, rest = stated(value)
      return nil if (held && held != letter) || (held.nil? && self.class.letters_in(self.class.without_initials(value)).any?)

      bare_words(held ? rest : value)
    end

    # Without the filler words, and what is left of them at the edges.
    def bare_words(text) = text&.gsub(VariantReading::FILLER, " ")&.squish&.gsub(EDGES, "").presence

    def stated(value) = self.class.stated(value)

    # The letters the listing knows: those the variants hold and those a
    # value it offers states, a version the import leaves out included.
    def known = @known ||= (letters + @offered.flat_map(&:values).filter_map { |value| stated(value.to_s.squish)&.first }).uniq

    # The letters the description's labelled lines run on to beyond those
    # the listing knows: a letter it does not know, with every letter from
    # A up to it labelled too. "A) Figure body / B) Base / C) Effect parts"
    # beside the versions A and B is such a list: of parts, not of
    # versions. A stray label is none ("P.S. Prototype shown", "H: 45cm").
    def beyond
      labelled = @description.labels
      (labelled - known).select { |letter| ("A"..letter).all? { |each| labelled.include?(each) } }
    end

    # The one text the description's lines labelled with the letter give,
    # where the option value itself states that letter. Nothing where the
    # labelled lines run on past the letters the listing knows (#beyond).
    def described(value, letter)
      return nil unless stated(value)&.first == letter && beyond.empty?

      texts = @description.worded(letter).reject(&:empty?).uniq
      texts.first if texts.one?
    end

    # The set's line, where code knows its members: every set has the same
    # value of the telling option, which no letter has.
    def set_line
      return nil if sets.empty? || option.nil?

      texts = sets.map { |variant| variant.options[option].to_s.squish }.uniq
      value = texts.first
      return nil unless texts.one? && value.present? && !values.value?(value)

      members = members_of(value) or return nil
      Line.new(label: COMBO, text: self.class.sentence(members), source: "letters", origin: "derived", details: { "option" => option, "value" => value, "members" => members })
    end

    # What an "Exclusive" adds, in the supplier's own words, where they name
    # it. Not where they have a word for a tier themselves ("Bonus deluxe
    # version"): that would explain one tier by another.
    def extra_line
      text = bare_words(extra)
      return nil unless passes?(text) && !text.match?(FOREIGN) && names_extra?(VariantPair.words(text))

      Line.new(label: EXCLUSIVE, text: text, source: "option", origin: "supplier", details: { "option" => @pair.tier, "value" => extra })
    end

    # Whether the words surely name a thing: they end with one, and none of
    # them is a word of the trade or of a tier.
    def names_extra?(words) = THINGS.include?(words.last) && !words.intersect?(TRADE_TALK) && !words.intersect?(VariantProposal::SCOPE_WORDS)

    # The members of a set. Where its value names letters ("A+B"): those,
    # in its order, at least two, none twice, each one a letter the
    # variants hold; a set that names a letter that is not on offer has no
    # line. Where the value is nothing but a set word ("Combo", "Full
    # set"): the two letters, only where the option offers nothing but the
    # two and the set. The set of a pair (#116) is the set of all the other
    # values by that rule, however it is worded: every letter, where each
    # other value the option offers has one. Any other value ("A+Bonus",
    # "Set of 3") names something code does not know.
    def members_of(value)
      return (letters if (offered - values.values - [ value ]).empty?) if paired? && @pair.set?(value)

      words = value.gsub(VariantReading::FILLER, " ").squish
      parts = words.gsub(SET_WORDS, " ").squish.split(BETWEEN).map(&:strip).reject(&:empty?)
      if parts.size >= 2 && parts.all? { |part| part.match?(/\A[A-Za-z]\z/) }
        named = parts.map(&:upcase)
        return (named if named.uniq.size == named.size && (named - letters).empty?)
      end

      letters if words.match?(BARE_SET) && letters.size == 2 && (offered - values.values - [ value ]).empty?
    end
  end
end
