module OlderProducts
  # Whether a card of the supplier's catalogue is a product of the shop, by
  # their titles alone (#51; docs/SHOPIFY.md, "The older products and the
  # supplier's catalogue"). Pure functions: no query, no request, no model,
  # no score and no share of words.
  #
  # A title of the shop has the form "Franchise - Name | … | by Studio": the
  # studio is the vendor, checked against the title's last part, and the name
  # is what Shopify::Likeness.title_name reads. The last part may name the
  # vendor without "by" as well ("… | Studio", "… | vom Studio"). A card names
  # its studio right after its marker: "【PRE-ORDER】Studio 1:6 Name". The
  # marker is the listing's state, whatever it says (#162): "【Early Bird】"
  # and "【PRE-ODRER】" are taken out like "【PRE-ORDER】".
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
  #           in the shop's title. What a card says of the listing and not of
  #           the statue is nothing left either (#162): LISTING_WORDS, and a
  #           material the shop's title names too. A scale counts only where
  #           both titles state one. A part both titles name leaves nothing
  #           over on either side, and neither does "Lifesize" beside a stated
  #           1:1 (#165). The franchise the shop's title itself
  #           names may stand on the card as well, whole and in its order
  #           ("Alien Stage Till" for "Alien Stage - Till"), where nothing
  #           joins it to another word (#joined?) and the caller says that it
  #           is no figure's name (repeats).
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
  #             :franchise_card  a card of the studio names the franchise and
  #                            nothing else: one listing may sell the figures
  #                            of the series as its options (#162)
  #             :unnamed_card  the title of a card of the studio does not say
  #                            in Latin letters which figure it shows
  #
  # A number such as "2.0", an edition, a theme or a part on one side only
  # leaves a word: such a card is near and does not fit, and a person
  # decides, unless the card shows the product's picture (#165;
  # Classes#by_picture). Then #against says what in the two titles speaks
  # against it all the same: a picture tells the figure, never its version,
  # its size or its kind; and since one picture may show several figures,
  # #same_name? says whether the two titles may name one figure at all.
  module Fit
    # Letters are compared inside a word only from this length on: two
    # letters are in too many words to say anything.
    LETTERS = 3
    # A studio's name is looked for in this many words after the marker.
    STUDIO_WITHIN = 6
    SCALE = /\A\d+:\d+\z/
    # What the shop's titles say of the kind of product ("1:6 Resin Statue"):
    # beside the glue words these tell no two statues apart. A closed list.
    DESCRIPTION = %w[resin polystone pvc vinyl abs pu].freeze
    # How a title says 1:1 in words: nothing more beside the scale itself.
    LIFESIZE = [ %w[lifesize], %w[life size] ].freeze
    LIFE = "1:1".freeze
    # What the supplier writes on a card of the listing, not of the statue
    # ("with LED", "Licensed"; owner, 2026-12-27, on #162). A closed list: no
    # word that can tell two statues apart.
    LISTING_WORDS = %w[led licensed].freeze
    # The words of a card that name no figure and no franchise.
    ASIDE = (LISTING_WORDS + DESCRIPTION).freeze
    # The words of a card's first tag that can tell two statues of one figure
    # apart ("【Bust】", "【EX Version】"), and any number there ("【2.0】"): such
    # a card is near and does not fit. A closed list: the editions the
    # successor rule knows (Imports::Successors::Titles::EQUAL), and three kinds
    # of product. Any other word of that tag is taken for the listing's state.
    APART = (Imports::Successors::Titles::EQUAL.to_a.flatten + %w[bust combo set]).freeze
    NUMBER = /\A\d/
    # The words that can tell two statues of one figure apart where the same
    # picture stands beside both (#165; #against): the supplier shows one
    # photo for several versions, sizes and kinds. A closed list, with an
    # example of each in the spec; a number says it as well, and so does a
    # letter beside one of VERSIONS or beside "type", and a number written
    # together with what it counts (NUMBERED). Wider than APART on purpose: a
    # word too many only leaves the choice to a person. What a figure wears or
    # does ("Beach", "Kimono") is a theme and none of these.
    TELLING = (APART + %w[
      ii iii iv a b c s q regular reg standard normal plus pro max ultra super ultimate prestige limited special premium classic original custom signature concept
      basic lite luxury elite sp collector collectors nsfw sfw
      variant alternative alternate alt bonus dlc upgrade upgraded reissue rerun remake replacement anniversary
      anime realistic naughty nude r18 cast castoff solid clear transparent metal metallic unpainted painted damaged muscle tattoo hair
      adult young old child childhood male female form mode pose standing sitting mask masked unmasked
      sd chibi deformed silicone pop popmax wcf kit gk action doll diorama dioram accessories accessory parts base head heads torso half full body fullbody
      lamp plaque mural wall picture painting mini small large big
      single solo two three duo trio double twin twins pair couple
      first second third
      color colour colors colored black white red blue green pink purple gold golden silver bronze copper yellow orange brown grey gray
    ]).freeze
    # Numbers in Roman letters that are a word or a letter elsewhere: they count
    # where nothing follows them ("Mira VI") or beside VERSIONS and "type" (#numeral?).
    NUMERALS = %w[v vi vii viii ix x].freeze
    # "×" as a title is read. As a number it is one of NUMERALS.
    SIGN = %w[x].freeze
    # A number written together with what it counts: "V2", "Ver2", "DLC1", "SS3".
    NUMBERED = /\A(?:v|ver|version|r|mk|gen|type|dlc|ss|ssj)\d+\z/
    # A letter beside "type" is one of several ("Type B"), as it is beside VERSIONS.
    TYPE = "type".freeze
    # "Version" by itself or beside any other word ("Summer Version") says that there is another one.
    VERSIONS = %w[version ver edition].freeze
    # Two of these words that say the same.
    SAME = { **Imports::Successors::Titles::EQUAL, "standard" => "regular", "normal" => "regular", "reg" => "regular", "golden" => "gold", "grey" => "gray", "colour" => "color", "dioram" => "diorama", "castoff" => "cast" }.freeze
    # The number of another statue of one figure ("Mira 2.0").
    SEQUEL = /(?<![\d.])\d+\.0(?!\d)/
    # A letter of another script than the Latin one.
    FOREIGN = /[^\p{Latin}\P{L}]/
    # From this length on, two words, or two studios' keys, that differ in one letter are alike.
    ALIKE_FROM = 4
    # What joins two figures on a card ("Mira & Tavi"): what it joins the
    # franchise to may be a second figure (#joined?).
    JOINS = %r{[&＆+＋×,，、・]|(?<=\p{L})\s?[/／]\s?(?=\p{L})|\b(?:and|with|vs)\b}i
    # What joins two figures where a picture is on both sides (#against). Wider
    # than JOINS, by which a title fits: "Mira x Tavi", "Mira ft. Tavi", "Mira - Tavi".
    JOINERS = %w[x vs ft feat featuring].freeze
    BESIDE = /#{JOINS}|\b(?:#{JOINERS.join('|')})\b|\s[-–—]\s/i
    # A tag in brackets ("【PRE-ORDER】", "[Sold out]").
    TAG = /【[^】]*】|\[[^\]]*\]/
    # What a name sets apart: in brackets of any kind, in quotes, or after a
    # colon ("Mira (Harbour)", "Mira 【Harbour】", "Mira “Harbour”", "Mira:
    # Harbour"). An apostrophe inside a word opens and closes nothing.
    SET_APART = /[(（\[［【「『《〈<{]([^)）\]］】」』》〉>}]*)|["“”„«»]([^"“”„«»]*)|(?<![\p{L}\p{N}])['‘’]([^'‘’]*)['‘’](?![\p{L}\p{N}])|[:：](.*)/m
    # The tag a card begins with, where a word follows it.
    FIRST_TAG = /\A\s*(?:#{TAG})(?=.*\p{L})/m
    # A title up to the first word that ends a studio's name.
    STUDIO_END = /\A.*?(?<![\p{L}\p{N}])(?:#{Imports::Names::STUDIO_WORDS.join('|')})(?![\p{L}\p{N}])/im
    # How the last part of a title names the vendor beside "by" and "von", which Shopify::Likeness.title_studio reads.
    VOM = /\Avom\s+/i

    # What a title of the shop says. problem: nil, or why the code compares
    # nothing by itself:
    #   title_form      the title's last part names no studio, or its name
    #                   has no Latin letter or digit
    #   studio_differs  the vendor and the studio the title names differ,
    #                   or the product has no vendor; none where the caller
    #                   says which of the two is the studio
    # studio: the one the product is compared as (the vendor; what a person said
    # the vendor is at the supplier; or the one of vendor and title the caller
    # names), and key: its key, both nil with a problem. keys: every key a card of this product may begin with,
    # for the cards a person is shown.
    # words: the name's; spelled: all of them, single letters and digits
    # included. parts: what the title says beside the franchise, the name,
    # the scale, the material, LISTING_WORDS and the studio (a theme, an
    # edition), what the title's last part or the vendor says beside the studio
    # the product is compared as included (#beside_studio). materials: the words of DESCRIPTION it names there. tokens:
    # the words a near card may share; short: those of two letters. out: what
    # is taken out of a card's words before the rest is looked at
    # (Imports::Successors::Titles.names). franchise: what stands before the
    # name, nil without it; franchise_key: Imports::Names.title_key of it;
    # before: its words; saga: its letters, nil where it shares a word with
    # the name. studios: the words of the vendor and of the studio the title
    # names, without the generic ones. folded: the name's words, the longer
    # ones apart from the short, and its letters, with their long vowels
    # short (#fold). telling: the words that can tell two statues apart
    # (#telling). several: whether the name joins two figures ("Mira & Tavi").
    # script: the letters of the title in another script than the Latin one.
    Subject = Data.define(:vendor, :named_studio, :studio, :key, :keys, :studios, :name, :words, :spelled, :letters, :parts, :materials, :tokens, :short, :folded, :out, :franchise, :franchise_key, :before, :saga, :scales, :problem, :telling, :several, :script)

    # What a card's title says: its words without the tag it begins with, the
    # listing's state and the scales, the words of that tag beyond the states
    # Imports::Successors::Titles knows, the scales (those in the tag
    # included), what its first words spell, the words before its "Studio" (all of them where it has none), what these spell as a
    # studio's key (without a "Studio" any of the prefixes), all its letters,
    # its words and neighbours as it is looked for (#spellings), the state its
    # first tag names (#state), whether it has a letter of another script, whether it begins with one or has no
    # Latin letter or digit at all (unreadable: no studio can be read), and
    # the title these words are of, for what only few cards are asked (#joins).
    Reading = Data.define(:words, :tag, :scales, :prefixes, :studio, :openings, :letters, :spellings, :state, :foreign, :unreadable, :title)

    # A card's words beyond its studio (#beyond): the words, the same as one
    # run of letters, those long enough to be looked for inside a name, those
    # of two letters, the words with the studio words and the glue words still
    # among them, and the words and the run of letters with their long vowels
    # short (#fold).
    Rest = Data.define(:words, :joined, :long, :short, :all, :folded, :folded_run)
    # A name with its long vowels short: its words, those to be looked for inside others, its letters, and whether that changed any.
    Folded = Data.define(:words, :long, :letters, :changed)

    # What speaks against a card that shows a product's picture (#against).
    # title: the card's. card, shop: the phrases that can tell two statues
    # apart and are in that title only, each as its words (#as_written).
    # scales: the two state scales that do not agree. material: the card names
    # another one than the shop's title. figures: "card" or "shop", whichever
    # title joins a second figure to the name and the other does not; or nil.
    # script: the two titles do not have the same words in another script than
    # the Latin one ("豪华版"), which none of the words above holds.
    Against = Data.define(:title, :card, :shop, :scales, :material, :figures, :script) do
      def any? = card.any? || shop.any? || scales || material || script || figures.present?
    end

    # What was read of a title before, kept for the life of the process:
    # reading a title is a pure function of its text, and a page compares a
    # thousand products with some thousand cards each time it is opened.
    # Emptied when it has grown past KEPT entries.
    KEPT = 50_000
    MEMORY = Concurrent::Map.new

    # Words that say neither which studio nor which figure.
    GENERIC = (Imports::Names::STUDIO_WORDS + Imports::Successors::Titles::GLUE).freeze
    # What stands beside a sign that joins two figures and is none.
    NO_FIGURE = (ASIDE + GENERIC + JOINERS).freeze

    module_function

    def remember(key)
      MEMORY.clear if MEMORY.size > KEPT
      MEMORY.compute_if_absent(key) { yield }
    end

    # studio: which of the vendor and the studio the title names it is, where the two differ and the caller knows.
    # known_as: the studio a person said the vendor is at the supplier (VendorDecision), as the catalogue writes it.
    def subject(title:, vendor:, studio: nil, known_as: nil) = remember([ :subject, title, vendor, studio, known_as ]) { read_subject(title, vendor, studio, known_as) }
    def read(title) = remember([ :card, title ]) { read_card(title) }

    def read_subject(title, vendor, studio, known_as)
      named = Shopify::Likeness.title_studio(title) || vendor_at_the_end(title, vendor)
      name = Shopify::Likeness.title_name(title)
      studio ||= known_as || vendor if [ vendor, *known_as ].any? { |one| Imports::Names.studio_key(one) == Imports::Names.studio_key(named) }
      key = Imports::Names.studio_key(studio)
      problem =
        if named.blank? || Imports::Names.slug(name).empty? then :title_form
        elsif key.empty? then :studio_differs
        end
      words = Shopify::Likeness.name_words(name)
      scales = Imports::Successors::Titles.words(title).grep(SCALE)
      written = written_parts(title, named)
      parts = without_lifesize(written, scales).uniq - Imports::Successors::Titles::GLUE
      beside = known_as && key == Imports::Names.studio_key(known_as) ? beside_known(named, vendor, known_as) : beside_studio(named, vendor, key)
      tokens = (words + (parts - DESCRIPTION).reject { |word| word.size < 2 } + numbers(name)).uniq
      before = franchise(title, name)
      Subject.new(
        vendor: vendor.to_s, named_studio: named, studio: (studio unless problem), key: (key unless problem), keys: keys([ vendor, named, *known_as ]),
        studios: [ vendor, named, *known_as ].map { |one| Shopify::Likeness.words(one) - Imports::Names::STUDIO_WORDS }.uniq,
        name: name, words: words, spelled: Shopify::Likeness.words(name), letters: Imports::Names.compact(name), parts: (parts | beside) - DESCRIPTION - LISTING_WORDS, materials: (parts | beside) & DESCRIPTION,
        tokens: tokens, short: short(tokens), folded: folded(words, Imports::Names.compact(name)), out: Imports::Successors::Titles.names(studio, name),
        franchise: before, franchise_key: (Imports::Names.title_key(before) if before), before: Shopify::Likeness.name_words(before), saga: saga(before, name),
        scales: scales, problem: problem, telling: telling(Shopify::Likeness.words(name) + [ nil ] + written + [ nil ] + beside), several: several?(name), script: title.to_s.scan(FOREIGN)
      )
    end

    # The vendor, where the title's last part names it after "vom" or nothing.
    # Any other last part ("Limited") may be anything.
    def vendor_at_the_end(title, vendor)
      *before, last = title.to_s.split("|")
      last = last.to_s.strip.sub(VOM, "")
      last if before.any? && Imports::Names.studio_key(last).present? && Imports::Names.studio_key(last) == Imports::Names.studio_key(vendor)
    end

    # The words of the title's parts between the name and the studio, but for the scale.
    def written_parts(title, named)
      parts = title.to_s.split("|").drop(1)
      parts = parts[0...-1] if named
      parts.flat_map { |part| said(part) }
    end

    # Words without LIFESIZE, where the same title states the scale it means (#165).
    def without_lifesize(words, scales)
      return words unless scales.include?(LIFE)

      LIFESIZE.reduce(words) do |left, spelled|
        at = left.each_cons(spelled.size).find_index(spelled)
        at ? left[...at] + left[(at + spelled.size)..] : left
      end
    end

    # What the title's last part and the vendor say beside the studio the
    # product is compared as, where the two differ: "EX Version" of "by Nimbus
    # Studio (EX Version)" is an edition, as it is between the bars, and "×
    # Vale Studio" is a partner. Where the last part names another studio
    # altogether, what stands after its "Studio".
    def beside_studio(named, vendor, key)
      last = said(named)
      beside = without_studio(last, key) || last.drop_while { |word| !Imports::Names::STUDIO_WORDS.include?(word) }
      beside |= without_studio(said(Shopify::Likeness.title_studio(vendor) || vendor), key) || []
      # "Nimbus Studi" is a slip of the pen, and says nothing more.
      beside.reject { |word| GENERIC.include?(word) || one_letter?(word, "studio") }
    end

    # The same where a person said which studio the vendor is at the supplier:
    # the vendor's own words are then that studio's name in the shop ("Nimbus
    # Collectibles" for "Nimbus Studio"), but for those that tell two statues
    # apart (APART): "Nimbus EX" still says an edition. What the title's last
    # part says beside either name counts as it does above.
    def beside_known(named, vendor, known_as)
      last = said(named)
      beside = [ vendor, known_as ].lazy.filter_map { |name| without_studio(last, Imports::Names.studio_key(name)) }.first ||
               last.drop_while { |word| !Imports::Names::STUDIO_WORDS.include?(word) }
      beside |= (last | said(vendor)).select { |word| APART.include?(word) } - said(known_as)
      beside.reject { |word| GENERIC.include?(word) || one_letter?(word, "studio") }
    end

    # The words beside the studio, nil where they do not hold it.
    def without_studio(words, key)
      words -= Imports::Names::STUDIO_WORDS
      run = Imports::Successors::Titles.runs(words, key)
      words.reject.with_index { |_, index| run.include?(index) } if run.any?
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
      tag = first_tag(title)
      scales, words = Imports::Successors::Titles.words(title).partition { |word| word.match?(SCALE) }
      if tag.any?
        after = title.sub(FIRST_TAG, " ")
        words = said(after)
      end
      plain = words - Imports::Names::STUDIO_WORDS
      prefixes = (1..[ plain.size, STUDIO_WITHIN ].min).map { |count| plain.first(count).join }
      studio = words.take_while { |word| !Imports::Names::STUDIO_WORDS.include?(word) }
      openings = studio.size < words.size ? [ studio.join ] : prefixes
      Reading.new(
        words: words, tag: tag, scales: scales, prefixes: prefixes, studio: studio, openings: openings, letters: words.join, spellings: spellings(words), state: state(title), foreign: title.to_s.match?(FOREIGN),
        unreadable: words.empty? || title.to_s.gsub(TAG, " ")[/\p{L}/].to_s.match?(FOREIGN), title: after || title.to_s
      )
    end

    # The words of the tag a card begins with that say another state than
    # those Imports::Successors::Titles knows ("PRE-ODRER", "Early Bird"),
    # none without one. A tag that names a studio is no state, and stays.
    def first_tag(title)
      tag = title.to_s[FIRST_TAG]
      # Nearly every card begins with a state, and says nothing else there.
      return [] unless tag&.downcase&.gsub(Imports::Successors::Titles::STATE, "")&.match?(/[\p{L}\p{N}]/)

      words = said(tag)
      words.intersect?(Imports::Names::STUDIO_WORDS) ? [] : words
    end

    # :pre_order or :in_stock where the tag a card begins with says that and
    # nothing else, by the spellings Imports::Successors::Titles knows; else
    # nil: a misspelt tag, "Early Bird" or "Sold out" does not say which.
    def state(title)
      tag = Normalization::Text.matchable(title.to_s[FIRST_TAG].to_s).gsub(/[【】\[\]]/, "").strip
      return unless tag.match?(/\A#{Imports::Successors::Titles::STATE}\z/)

      { "pre" => :pre_order, "in" => :in_stock }[tag[/\A(?:pre|in)/]]
    end

    # A title's words without the listing's state and the scales.
    def said(title) = Imports::Successors::Titles.words(title).grep_v(SCALE)

    # Where on a card something may join two figures: after how many of the card's letters (Reading#letters).
    def joins(reading, by = JOINS) = remember([ :joins, reading.title, by.equal?(JOINS) ]) { reading.title.to_enum(:scan, by).map { said(Regexp.last_match.pre_match).sum(&:size) } }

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

    # rest: #beyond of the card for the subject's keys, where the caller has
    # it. A word of the name in the tag the card begins with counts as well.
    def near?(reading, subject, rest = beyond(reading, subject.keys))
      rest.words.intersect?(subject.tokens) ||
        subject.tokens.any? { |word| word.size >= LETTERS && rest.joined.include?(word) } || rest.long.any? { |word| subject.letters.include?(word) } ||
        spelled_apart?(rest, subject) || rest.all.intersect?(subject.words) || reading.tag.intersect?(subject.tokens)
    end

    # Whether a card has a word of the figure's name, or its letters, as #near?
    # asks it: what the shop's title says beside the name ("Bust") does not count.
    def names_figure?(reading, subject)
      rest = beyond(reading, subject.keys)
      rest.words.intersect?(subject.words) || rest.all.intersect?(subject.words) || spelled_apart?(rest, subject) ||
        subject.words.any? { |word| word.size >= LETTERS && rest.joined.include?(word) } || rest.long.any? { |word| subject.letters.include?(word) }
    end

    # Whether nothing in the names of the two titles says that a card shows
    # another figure than the product (#165): asked of a card that shows its
    # picture, since one picture may show several figures. The card names the
    # whole figure, whatever else it says; or it says less, and nothing beyond
    # the shop's title: its studio, the franchise, ASIDE and GENERIC aside.
    # Where each names what the other does not ("Captain Mira" and "Captain
    # Tavi"), one shared word says nothing. The studio is no part of a name.
    # repeats: whether the franchise is no figure's name, as for #fits?: on a
    # card "Tavi Vale" may be another figure than "Tavi - Mira Vale".
    def same_name?(reading, subject, repeats: false)
      words = without(reading, studio_on(reading, subject) + (repeats ? saga_on(reading, subject) : [])).compact
      name = (subject.spelled - NO_FIGURE).presence || subject.spelled
      return true if Imports::Successors::Titles.spelled?(words, name, subject.letters) || (name.map { |word| fold(word) } - words.map { |word| fold(word) }).empty?

      over = words - NO_FIGURE - subject.spelled - subject.parts - (repeats ? subject.before : [])
      over.empty? || (over.join.size >= LETTERS && subject.letters.include?(over.join))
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
      !apart?(reading) && of?(reading, subject.key) && near?(reading, subject, rest) &&
        named?(reading, subject) &&
        (nothing_over?(reading, reading.words, subject) || (repeats && nothing_over?(reading, without_saga(reading, subject), subject) && !joined?(reading, subject))) &&
        (subject.scales.empty? || reading.scales.empty? || subject.scales.sort == reading.scales.sort)
    end

    # Whether the tag the card begins with says which of two statues it shows.
    def apart?(reading) = reading.tag.any? { |word| APART.include?(word) || word.match?(NUMBER) }

    # Whether a card names every word of the figure's name.
    def named?(reading, subject) = Imports::Successors::Titles.spelled?(reading.words, subject.spelled, subject.letters)

    # Whether neither title says a word the other does not: what the card's
    # words leave is what the shop's title says beside the name, word for word
    # ("… | 1:1 Resin Bust | …" and "Nimbus Studio 1:1 Mira Bust"; #165), and
    # mostly that is nothing on either side.
    def nothing_over?(reading, words, subject)
      left(without_lifesize(words, reading.scales), subject) - subject.materials == subject.parts.map { |part| Imports::Successors::Titles::EQUAL.fetch(part, part) }.uniq.sort
    end

    # The card's words beyond the studio, the name and LISTING_WORDS.
    def left(words, subject) = Imports::Successors::Titles.left_without(words, subject.out) - LISTING_WORDS

    # Whether two cards that fit a title say the same beyond that, and the
    # same scales. The franchise, a material or a scale on one of them only is
    # a difference, and so are letters of another script, which the words do not hold.
    def same?(one, other, subject) = same_words?(one, other, subject) && one.scales.sort == other.scales.sort
    def same_words?(one, other, subject) = [ one, other ].map { |reading| [ left(reading.words, subject), reading.title.scan(FOREIGN) ] }.uniq.one?

    # What the two titles say that a picture both show does not settle
    # (Against): asked of a card that shows a product's picture, near it or of
    # a studio written alike. A theme, the franchise or another spelling of
    # the name on one side only is nothing against it. title: the card's as it stands there.
    def against(reading, subject, title: reading.title)
      theirs = card_words(reading, subject)
      card = telling([ *reading.tag, nil, *theirs ])
      material = theirs & DESCRIPTION
      second = second_figure?(reading, theirs)
      Against.new(
        title: title, card: card.except(*subject.telling.keys).values.uniq, shop: subject.telling.except(*card.keys).values.uniq,
        scales: !same_size?(reading, subject), material: subject.materials.any? && (material - subject.materials).any?,
        figures: ({ true => "card", false => "shop" }[second] if second != subject.several), script: title.scan(FOREIGN) != subject.script
      )
    end

    # Whether the scales do not speak against each other: one title states
    # none, both the same, or the card several with the product's among them.
    def same_size?(reading, subject) = reading.scales.empty? || (subject.scales - reading.scales).empty?

    # The card's words beyond the studio it begins with and the franchise the
    # shop's title names, each of these as nil.
    def card_words(reading, subject) = without(reading, studio_on(reading, subject) + saga_on(reading, subject))
    def without(reading, taken) = reading.words.map.with_index { |word, index| word unless taken.include?(index) }

    # Where the studio stands on the card. Of one written another way than the
    # shop's, the words before its "Studio".
    def studio_on(reading, subject)
      studio = subject.keys.select { |key| of?(reading, key) }.flat_map { |key| Imports::Successors::Titles.runs(reading.words, key) }
      studio.empty? && reading.studio.size < reading.words.size ? (0...reading.studio.size).to_a : studio
    end

    # { a word of TELLING, a number, a letter beside "version" or "type", or "version"
    # itself where it stands beside none of these => the words of the phrase
    # it stands in ("ex", "version"; "2", "0") }. nil among the words parts
    # them. One word for those that say the same (SAME).
    def telling(words)
      single = ->(word) { word&.match?(/\A[a-z]\z/) }
      tells = ->(word) { word && (TELLING.include?(word) || word.match?(NUMBER) || word.match?(NUMBERED)) }
      marked = words.each_with_index.map do |word, index|
        beside = [ (words[index - 1] if index.positive?), words[index + 1] ]
        next word if tells.(word) || ((single.(word) || NUMERALS.include?(word)) && beside.intersect?([ *VERSIONS, TYPE ])) || numeral?(words, index) || (word == TYPE && beside.any?(&single))

        "version" if VERSIONS.include?(word)
      end
      marked.each_index.to_a.chunk_while { |one, other| marked[one] && marked[other] }.each_with_object({}) do |run, found|
        told = marked.values_at(*run).compact
        told -= [ "version" ] if told.any? { |word| word != "version" }
        told.each { |word| found[SAME.fetch(word, word)] ||= words.values_at(*run) }
      end
    end

    # Whether a word of NUMERALS is a number: nothing follows but words that name no
    # figure ("Mira V with LED"): not the sign in "Nimbus Studio X Vale".
    def numeral?(words, index)
      NUMERALS.include?(words[index]) && words[(index + 1)..].take_while(&:itself).all? { |word| NO_FIGURE.include?(word) }
    end

    # The words that stand in one of the two titles only (#165): asked of a card a
    # model takes for the product, since a picture does not show what only a
    # title says ("Harbour", "Elite"), and no list has every such word. None
    # of them is a word of the franchise, the listing's state, a scale, one of
    # NO_FIGURE, the shop's sign between two names ("Nimbus x Vale"), or the
    # studio where the card writes it: its word elsewhere may be a theme. Nor
    # one of the figure's name: the card may say less of that than the shop's
    # title ("Mira" of "Mira Vale", #name_beyond), but for what the name sets
    # apart ("Mira (Harbour)", SET_APART). [ the card's, the shop's ]
    def one_sided(reading, subject)
      same = ->(word) { fold(SAME.fetch(word, word)) }
      words = card_words(reading, subject)
      name = Imports::Successors::Titles.runs(words.map(&:to_s), subject.letters)
      theirs = words.reject.with_index { |word, index| word.nil? || name.include?(index) } - NO_FIGURE
      ours = subject.parts + (said(subject.name.to_s.scan(SET_APART).join(" ")) - NO_FIGURE) - SIGN
      shop, card = [ ours + subject.spelled + subject.before, reading.words + reading.tag ].map { |all| all.to_set(&same) }
      [ theirs.reject { |word| shop.include?(same.(word)) }.uniq, ours.reject { |word| card.include?(same.(word)) }.uniq ]
    end

    # The words of the figure's name in the shop's title that the card does not have ("Vale", beside a card "Mira").
    def name_beyond(reading, subject)
      return [] if reading.letters.include?(subject.letters)

      said = (reading.words + reading.tag).to_set { |word| fold(SAME.fetch(word, word)) }
      (subject.spelled - NO_FIGURE - SIGN).reject { |word| said.include?(fold(SAME.fetch(word, word))) }.uniq
    end

    # Such a phrase as a title writes it: "EX version", "2.0".
    def as_written(phrase, title) = title.to_s[Regexp.new("(?<![[:alnum:]])#{phrase.join('[^[:alnum:]]*')}(?![[:alnum:]])", Regexp::IGNORECASE)] || phrase.join(" ")

    # Whether a name joins two figures ("Mira & Tavi", "Mira with Tavi", "Mira - Tavi").
    def several?(name) = name.to_s.to_enum(:scan, BESIDE).any? { Regexp.last_match.then { |sign| figure?(sign.pre_match) && figure?(sign.post_match) } }
    def figure?(text) = (said(text) - NO_FIGURE).any?

    # The same of a card, whose studio and franchise are no figure: "Nimbus × Vale Studio", "Light and Shade", "with LED".
    def second_figure?(reading, words)
      ends = 0
      places = reading.words.each_with_index.filter_map { |word, index| (ends += word.size).then { |to| [ to - word.size, to ] if words[index] && !NO_FIGURE.include?(word) } }
      joins(reading, BESIDE).any? { |at| places.any? { |_, to| to <= at } && places.any? { |from, _| from >= at } }
    end

    # The card's words without the franchise the shop's title names.
    def without_saga(reading, subject)
      run = saga_on(reading, subject)
      reading.words.reject.with_index { |_, index| run.include?(index) }
    end

    # Where the franchise stands on the card, the first time it stands there
    # whole; a part of it stays a word.
    def saga_on(reading, subject) = subject.saga ? Imports::Successors::Titles.runs(reading.words, subject.saga) : []

    # Whether something joins the franchise on the card to what stands right
    # before or right after it ("Made-up Saga & Mira"), glue words between
    # them aside. A sign inside the franchise ("Light and Shade"), inside the
    # studio or inside the name says nothing about it.
    def joined?(reading, subject)
      run = saga_on(reading, subject)
      return false if run.empty?

      glue = ->(word) { Imports::Successors::Titles::GLUE.include?(word) }
      before, after = reading.words[...run.first], reading.words[(run.last + 1)..]
      first = before.sum(&:size)
      last = first + reading.words[run.first..run.last].sum(&:size)
      from = first - before.reverse.take_while(&glue).sum(&:size)
      to = last + after.take_while(&glue).sum(&:size)
      joins(reading).any? { |at| at.between?(from, first) || at.between?(last, to) }
    end

    # Why a card that is not near may be the product all the same, or nil.
    # franchise: whether what the title has before its name is known to be a
    # franchise.
    def doubt(reading, subject, rest = beyond(reading, subject.keys), franchise: false)
      return (:studio_alike if near?(reading, subject, rest) && alike?(reading, subject)) if subject.keys.none? { |key| of?(reading, key) }
      return :name_alike if long_vowels?(rest, subject.folded) || rest.words.any? { |word| subject.words.any? { |name| one_letter?(word, name) } }
      # The title may be the wrong way round: every word before the name is on the card.
      return :title_order if !franchise && subject.before.any? && (subject.before - rest.words).empty?

      return :unnamed_card if reading.foreign || rest.words.none? { |word| word.match?(/[a-z]/) }

      :franchise_card if franchise_alone?(rest, subject)
    end

    # Whether a card says words of the franchise and nothing else of a figure: the listing's words and the material aside.
    def franchise_alone?(rest, subject)
      # Asked for every card of a studio: most have a word that is no part of the franchise, by itself or in its letters.
      return false unless subject.franchise && rest.words.all? { |word| ASIDE.include?(word) || subject.franchise_key.include?(word) }

      words = rest.words - ASIDE
      words.any? && ((words - Shopify::Likeness.words(subject.franchise)).empty? || words.join == subject.franchise_key)
    end

    # Whether a name and a card share a word, or one holds the other's letters, once their long vowels are short (as in #near?).
    def long_vowels?(rest, name)
      return false unless name.changed || rest.folded_run != rest.joined

      rest.folded.intersect?(name.words) || name.long.any? { |word| rest.folded_run.include?(word) } || rest.folded.any? { |word| word.size >= LETTERS && name.letters.include?(word) }
    end

    # The studio a card's title names, as it writes it: what stands before the
    # scale, or up to its "Studio" ("【PRE-ORDER】Nimbus Studio 1:6 Mira" and
    # "Nimbus 1:6 Mira"). nil where neither says where the name ends. For the
    # list a person chooses a studio from; no class rests on it.
    def studio_name(title)
      text = title.to_s.sub(FIRST_TAG) { |tag| said(tag).intersect?(Imports::Names::STUDIO_WORDS) ? tag : " " }
      name = [ text[/\A.*?(?=#{Normalization::Scale::PATTERN})/m], text[STUDIO_END] ].compact.min_by(&:size)&.squish
      name if name.present? && name.match?(/\A[\p{Latin}\p{N}]/) && Imports::Names.studio_key(name).present?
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
        names_studio?(reading, [ key ]) || reading.openings.any? do |opening|
          (key.size >= LETTERS && opening.start_with?(key)) || (opening.size >= LETTERS && key.start_with?(opening)) || one_letter?(opening, key)
        end
      end
    end

    # Whether one of these studios' names stands on a card, wherever in its title.
    def names_studio?(reading, keys) = keys.any? { |key| reading.letters.include?(key) && Imports::Successors::Titles.runs(reading.words, key).any? }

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
