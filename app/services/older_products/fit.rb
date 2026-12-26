module OlderProducts
  # Whether a card of the supplier's catalogue is a product of the shop, by
  # their titles alone (#51; docs/SHOPIFY.md, "The older products and the
  # supplier's catalogue"). Pure functions: no query, no request, no model,
  # no score and no share of words.
  #
  # A title of the shop has the form "Franchise - Name | … | by Studio": the
  # studio is the vendor, checked against the title's last part, and the name
  # is what Shopify::Likeness.title_name reads. A card names its studio right
  # after its marker: "【PRE-ORDER】Studio 1:6 Name".
  #
  #   of?     the card's words begin with the studio's key
  #           (Imports::Names.studio_key): "Ling Yue Studio" and "LingYue"
  #           are one. Words that say nothing about which studio
  #           (Names::STUDIO_WORDS) are skipped.
  #   near?   a card of the studio shares a word of the name, or of what the
  #           shop's title says beside it (a theme, an edition), or one holds
  #           the other's letters ("Robin" and "NicoRobin", "Hu Tao" and
  #           "HuTao", "2B" and "2 B"). Wider than the fit on purpose: a near
  #           card keeps a product from "no longer listed".
  #   fits?   near, of the studio's whole key, the card names every word of
  #           the name, and beyond the listing's state, the studio, the name
  #           and the glue words nothing is left on the card
  #           (Imports::Successors::Titles, as for a successor listing) nor
  #           in the shop's title. A scale counts only where both titles
  #           state one. The franchise the shop's title itself names may
  #           stand on the card as well, whole and in its order ("Alien
  #           Stage Till" for "Alien Stage - Till"), where the caller says
  #           that it is no figure's name (repeats).
  #   doubt   why a card that is not near may be the product all the same, or
  #           nil. It never makes a product "still listed"; it only keeps
  #           one from "no longer listed":
  #             :name_alike    a card of the studio has a word that differs
  #                            from one of the name's in one letter only
  #                            (#one_letter?): "Orrin" and "Orin"; or in the
  #                            length of its vowels (#fold): "Toshiro" and
  #                            "Toushirou"
  #             :studio_alike  the name agrees, and the studio only nearly
  #                            (#alike?)
  #             :title_order   a card of the studio names what the shop's
  #                            title has in the franchise's place: the title
  #                            may be written the wrong way round
  #             :unnamed_card  the title of a card of the studio does not say
  #                            in Latin letters which figure it shows
  #
  # A number such as "2.0", an edition, a theme or a part on one side only
  # leaves a word: such a card is near and does not fit, and a person
  # decides.
  module Fit
    # Letters are compared inside a word only from this length on: two
    # letters are in too many words to say anything.
    LETTERS = 3
    # A studio's name is looked for in this many words after the marker.
    STUDIO_WITHIN = 6
    SCALE = /\A\d+:\d+\z/
    # What the shop's titles say of the kind of product ("1:6 Resin Statue"):
    # beside the glue words these tell no two statues apart. A closed list.
    DESCRIPTION = %w[resin polystone pvc vinyl abs].freeze
    # The number of another statue of one figure ("Mira 2.0").
    SEQUEL = /(?<![\d.])\d+\.0(?!\d)/
    # A letter of another script than the Latin one.
    FOREIGN = /[^\p{Latin}\P{L}]/
    # From this length on, two words, or two studios' keys, that differ in one letter are alike.
    ALIKE_FROM = 4
    # What joins two figures on a card ("Mira & Tavi"): such a card may be a
    # set, so that no word on it is taken for a franchise's.
    JOINS = %r{[&＆+＋×,，、・]|(?<=\p{L})\s?[/／]\s?(?=\p{L})|\b(?:and|with|vs)\b}i
    # A tag in brackets ("【PRE-ORDER】", "[Sold out]").
    TAG = /【[^】]*】|\[[^\]]*\]/

    # What a title of the shop says. problem: nil, or why the code compares
    # nothing by itself:
    #   title_form      the title's last part names no studio, or its name
    #                   has no Latin letter or digit
    #   studio_differs  the vendor and the studio the title names differ,
    #                   or the product has no vendor
    # key: the studio's key, nil with a problem. keys: every key a card of
    # this product may begin with, for the cards a person is shown.
    # words: the name's; spelled: all of them, single letters and digits
    # included. parts: what the title says beside the franchise, the name,
    # the scale, the material and the studio (a theme, an edition). tokens:
    # the words a near card may share; short: those of two letters. out: what
    # is taken out of a card's words before the rest is looked at
    # (Imports::Successors::Titles.names). franchise: what stands before the
    # name, nil without it; franchise_key: Imports::Names.title_key of it;
    # before: its words; saga: its letters, nil where it shares a word with
    # the name. studios: the words of the vendor and of the studio the title
    # names, without the generic ones. folded: the name's words, the longer
    # ones apart from the short, and its letters, with their long vowels
    # short (#fold).
    Subject = Data.define(:vendor, :named_studio, :key, :keys, :studios, :name, :words, :spelled, :letters, :parts, :tokens, :short, :folded, :out, :franchise, :franchise_key, :before, :saga, :scales, :problem)

    # What a card's title says: its words without the listing's state and
    # the scales, the scales, what its first words spell, the words before
    # its "Studio" (all of them where it has none), what these spell as a
    # studio's key (without a "Studio" any of the prefixes), all its letters,
    # its words and neighbours as it is looked for (#spellings), whether it
    # has a letter of another script, whether it begins with one or has no
    # Latin letter or digit at all (unreadable: no studio can be read), and
    # whether it may join two figures (JOINS).
    Reading = Data.define(:words, :scales, :prefixes, :studio, :openings, :letters, :spellings, :foreign, :unreadable, :joins)

    # A card's words beyond its studio (#beyond): the words, the same as one
    # run of letters, those long enough to be looked for inside a name, those
    # of two letters, the words with the studio words and the glue words still
    # among them, and the words and the run of letters with their long vowels
    # short (#fold).
    Rest = Data.define(:words, :joined, :long, :short, :all, :folded, :folded_run)
    # A name with its long vowels short: its words, those to be looked for inside others, its letters, and whether that changed any.
    Folded = Data.define(:words, :long, :letters, :changed)

    # What was read of a title before, kept for the life of the process:
    # reading a title is a pure function of its text, and a page compares a
    # thousand products with some thousand cards each time it is opened.
    # Emptied when it has grown past KEPT entries.
    KEPT = 50_000
    MEMORY = Concurrent::Map.new

    # Words that say neither which studio nor which figure.
    GENERIC = (Imports::Names::STUDIO_WORDS + Imports::Successors::Titles::GLUE).freeze

    module_function

    def remember(key)
      MEMORY.clear if MEMORY.size > KEPT
      MEMORY.compute_if_absent(key) { yield }
    end

    def subject(title:, vendor:) = remember([ :subject, title, vendor ]) { read_subject(title, vendor) }
    def read(title) = remember([ :card, title ]) { read_card(title) }

    def read_subject(title, vendor)
      named = Shopify::Likeness.title_studio(title)
      name = Shopify::Likeness.title_name(title)
      key = Imports::Names.studio_key(vendor)
      problem =
        if named.blank? || Imports::Names.slug(name).empty? then :title_form
        elsif key.empty? || key != Imports::Names.studio_key(named) then :studio_differs
        end
      words = Shopify::Likeness.name_words(name)
      parts = read_parts(title, named)
      tokens = (words + parts.reject { |word| word.size < 2 } + numbers(name)).uniq
      before = franchise(title, name)
      Subject.new(
        vendor: vendor.to_s, named_studio: named, key: (key unless problem), keys: keys([ vendor, named ]),
        studios: [ vendor, named ].map { |studio| Shopify::Likeness.words(studio) - Imports::Names::STUDIO_WORDS }.uniq,
        name: name, words: words, spelled: Shopify::Likeness.words(name), letters: Imports::Names.compact(name), parts: parts,
        tokens: tokens, short: short(tokens), folded: folded(words, Imports::Names.compact(name)), out: Imports::Successors::Titles.names(vendor, name),
        franchise: before, franchise_key: (Imports::Names.title_key(before) if before), before: Shopify::Likeness.name_words(before), saga: saga(before, name),
        scales: Imports::Successors::Titles.words(title).grep(SCALE), problem: problem
      )
    end

    # The words of the title's parts between the name and the studio, but
    # for the scale, the glue words and DESCRIPTION.
    def read_parts(title, named)
      parts = title.to_s.split("|").drop(1)
      parts = parts[0...-1] if named
      parts.flat_map { |part| Imports::Successors::Titles.words(part).grep_v(SCALE) }.uniq - Imports::Successors::Titles::GLUE - DESCRIPTION
    end

    # The single digits of a name ("No. 9"), but for a scale's and those of a "2.0".
    def numbers(name) = Shopify::Likeness.words(name.gsub(Normalization::Scale::PATTERN, " ").gsub(SEQUEL, " ")).grep(/\A\d\z/)

    # What the title has before its name ("Made-up Saga" of "Made-up Saga - Mira"), or nil.
    def franchise(title, name)
      head = title.to_s.split("|").first.to_s.strip
      head.split(Shopify::Likeness::SEPARATOR, 2).first.presence unless head == name
    end

    # The letters of the franchise a title names, or nil where one of its words is a word of the figure's name too.
    def saga(franchise, name) = (Imports::Names.compact(franchise).presence unless Shopify::Likeness.words(franchise).intersect?(Shopify::Likeness.words(name)))

    # Long vowels as short ones: Japanese names are written either way
    # ("Toushirou" and "Toshiro", "Kuujou" and "Kujo"). For a doubt only.
    def fold(text) = text.gsub(/ou|oo/, "o").gsub("uu", "u")

    def folded(words, letters)
      short = words.map { |word| fold(word) }
      Folded.new(words: short, long: short.select { |word| word.size >= LETTERS }, letters: fold(letters), changed: fold(letters) != letters)
    end

    # Every key a card of these studios may begin with: each name's key, of
    # a collaboration that of each part (Shopify::Likeness.studio_keys), and
    # the name written as one word ("NimbusStudio").
    def keys(studios) = (Shopify::Likeness.studio_keys(studios) + Array(studios).compact.map { |studio| Imports::Names.compact(studio) }).reject(&:empty?).uniq

    def read_card(title)
      scales, words = Imports::Successors::Titles.words(title).partition { |word| word.match?(SCALE) }
      plain = words - Imports::Names::STUDIO_WORDS
      prefixes = (1..[ plain.size, STUDIO_WITHIN ].min).map { |count| plain.first(count).join }
      studio = words.take_while { |word| !Imports::Names::STUDIO_WORDS.include?(word) }
      openings = studio.size < words.size ? [ studio.join ] : prefixes
      said = title.to_s.gsub(TAG, " ")
      Reading.new(
        words: words, scales: scales, prefixes: prefixes, studio: studio, openings: openings, letters: words.join, spellings: spellings(words), foreign: title.to_s.match?(FOREIGN),
        unreadable: words.empty? || said[/\p{L}/].to_s.match?(FOREIGN), joins: said.gsub(Normalization::Scale::PATTERN, " ").match?(JOINS)
      )
    end

    def of?(reading, key) = reading.prefixes.include?(key)

    # The card's words beyond the studio it begins with, the words of a
    # studio's name and the glue words.
    def beyond(reading, keys)
      studio = keys.select { |key| of?(reading, key) }.flat_map { |key| Imports::Successors::Titles.runs(reading.words, key) }
      all = (reading.words.each_index.to_a - studio).map { |index| reading.words[index] }
      words = all - GENERIC
      Rest.new(words: words, joined: words.join, long: words.select { |word| word.size >= LETTERS }, short: short(words), all: all, folded: words.map { |word| fold(word) }, folded_run: fold(words.join))
    end

    def short(words) = words.select { |word| word.size == LETTERS - 1 }

    # rest: #beyond of the card for the subject's keys, where the caller has it.
    def near?(reading, subject, rest = beyond(reading, subject.keys))
      rest.words.intersect?(subject.tokens) ||
        subject.tokens.any? { |word| word.size >= LETTERS && rest.joined.include?(word) } || rest.long.any? { |word| subject.letters.include?(word) } ||
        spelled_apart?(rest, subject) || rest.all.intersect?(subject.words)
    end

    # Words too short to be looked for inside others, written together on one
    # side and apart on the other ("2B" and "2 B", "C.C." and "CC"); and a
    # name of two letters at the beginning or the end of a word ("Ai" and
    # "HoshinoAi"; "Io" is not in "Violet").
    def spelled_apart?(rest, subject)
      subject.short.any? { |word| Imports::Successors::Titles.runs(rest.words, word).any? } ||
        rest.short.any? { |word| Imports::Successors::Titles.runs(subject.spelled, word).any? } ||
        subject.letters.size == LETTERS - 1 && rest.words.any? { |word| word.start_with?(subject.letters) || word.end_with?(subject.letters) }
    end

    # A title without the form has no key, and nothing is of its studio.
    # repeats: whether the franchise of the shop's title may stand on the card.
    def fits?(reading, subject, rest = beyond(reading, subject.keys), repeats: false)
      subject.parts.empty? && of?(reading, subject.key) && near?(reading, subject, rest) &&
        Imports::Successors::Titles.spelled?(reading.words, subject.spelled, subject.letters) &&
        (nothing_left?(reading.words, subject) || (repeats && !reading.joins && nothing_left?(without_saga(reading, subject), subject))) &&
        (subject.scales.empty? || reading.scales.empty? || subject.scales.sort == reading.scales.sort)
    end

    def nothing_left?(words, subject) = Imports::Successors::Titles.left_without(words, subject.out).empty?

    # The card's words without the franchise the shop's title names, the
    # first time it stands there whole; a part of it stays a word.
    def without_saga(reading, subject)
      saga = subject.saga ? Imports::Successors::Titles.runs(reading.words, subject.saga) : []
      reading.words.reject.with_index { |_, index| saga.include?(index) }
    end

    # Why a card that is not near may be the product all the same, or nil.
    # franchise: whether what the title has before its name is known to be a
    # franchise.
    def doubt(reading, subject, rest = beyond(reading, subject.keys), franchise: false)
      return (:studio_alike if near?(reading, subject, rest) && alike?(reading, subject)) if subject.keys.none? { |key| of?(reading, key) }
      return :name_alike if long_vowels?(rest, subject.folded) || rest.words.any? { |word| subject.words.any? { |name| one_letter?(word, name) } }
      # The title may be the wrong way round: every word before the name is on the card.
      return :title_order if !franchise && subject.before.any? && (subject.before - rest.words).empty?

      :unnamed_card if reading.foreign || rest.words.none? { |word| word.match?(/[a-z]/) }
    end

    # Whether a name and a card share a word, or one holds the other's letters, once their long vowels are short (as in #near?).
    def long_vowels?(rest, name)
      return false unless name.changed || rest.folded_run != rest.joined

      rest.folded.intersect?(name.words) || name.long.any? { |word| rest.folded_run.include?(word) } || rest.folded.any? { |word| word.size >= LETTERS && name.letters.include?(word) }
    end

    # Whether a card that does not begin with the studio may still be of it:
    # the studio stands further back ("Vale × Nimbus Studio Mira"), the first
    # word of one is a word of the other ("Black Nimbus" and "Nimbus"; a word
    # further back, as in "Vale Art" and "Nimbus Art", says nothing), one
    # begins with the other ("Nimbus" and "Nimbus Art"), or they differ in one
    # letter or in the order of their letters. No score: each is there or not.
    def alike?(reading, subject)
      return true if subject.studios.any? { |words| first_word?(words, reading.studio) || first_word?(reading.studio, words) }

      subject.keys.any? do |key|
        (reading.letters.include?(key) && Imports::Successors::Titles.runs(reading.words, key).any?) || reading.openings.any? do |opening|
          (key.size >= LETTERS && opening.start_with?(key)) || (opening.size >= LETTERS && key.start_with?(opening)) || one_letter?(opening, key)
        end
      end
    end

    def first_word?(words, others) = words.first.to_s.size >= LETTERS && others.include?(words.first)

    # Whether two words or keys differ in one letter (another, one more, one less) or in the order of their letters only.
    # Their digits have to be the same: "Unit18" and "Unit19" are two.
    def one_letter?(one, other)
      # Asked for every word of a name with every word of every card of its studio: the lengths first, they rule out most, and no copy of a word.
      return false if (one.size - other.size).abs > 1

      one, other = other, one if one.size > other.size
      return false if one.size < ALIKE_FROM

      same = 0
      same += 1 while same < one.size && one.getbyte(same) == other.getbyte(same)
      # The letters after the one that differs, which have to be the same.
      after = one.size == other.size ? one.size - same - 1 : one.size - same
      after -= 1 while after.positive? && one.getbyte(-after) == other.getbyte(-after)
      alike = !after.positive? || (one.size == other.size && one.sum == other.sum && one.chars.sort == other.chars.sort)
      alike && one.tr("a-z", "") == other.tr("a-z", "")
    end

    # The words a card may be found by, and those a product looks for: single
    # words, and two neighbours as one word ("Tavi Orn" and "TaviOrn").
    def spellings(words) = (words + words.each_cons(2).map(&:join)).uniq
  end
end
