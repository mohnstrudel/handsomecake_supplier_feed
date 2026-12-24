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
  #   near?   a card of the studio shares a word of the name, or one holds
  #           the other's letters ("Robin" and "NicoRobin", "Hu Tao" and
  #           "HuTao"). Wider than the fit on purpose: a near card keeps a
  #           product from "no longer listed".
  #   fits?   near, of the studio's whole key, the card names every word of
  #           the name, and beyond the listing's state, the studio, the name
  #           and the glue words nothing is left on the card
  #           (Imports::Successors::Titles, as for a successor listing). A
  #           scale counts only where both titles state one.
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

    # What a title of the shop says. problem: nil, or why the code compares
    # nothing by itself:
    #   title_form      the title's last part names no studio, or its name
    #                   has no Latin letter or digit
    #   studio_differs  the vendor and the studio the title names differ,
    #                   or the product has no vendor
    # key: the studio's key, nil with a problem. keys: every key a card of
    # this product may begin with, for the cards a person is shown.
    Subject = Data.define(:vendor, :named_studio, :key, :keys, :name, :words, :letters, :scales, :problem) do
      def form? = problem.nil?
    end

    # What a card's title says: its words without the listing's state and
    # the scales, the scales, and what its first words spell.
    Reading = Data.define(:words, :scales, :prefixes)

    # A card's words beyond its studio (#beyond): the words, the same as one
    # run of letters, and those long enough to be looked for inside a name.
    Rest = Data.define(:words, :joined, :long)

    # What was read of a title before, kept for the life of the process:
    # reading a title is a pure function of its text, and a page compares a
    # thousand products with some thousand cards each time it is opened.
    # Emptied when it has grown past KEPT entries.
    KEPT = 50_000
    MEMORY = Concurrent::Map.new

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
      Subject.new(
        vendor: vendor.to_s, named_studio: named, key: (key unless problem), keys: keys([ vendor, named ]),
        name: name, words: Shopify::Likeness.name_words(name), letters: Imports::Names.compact(name),
        scales: Imports::Successors::Titles.words(title).grep(SCALE), problem: problem
      )
    end

    # Every key a card of these studios may begin with: each name's key, of
    # a collaboration that of each part (Shopify::Likeness.studio_keys), and
    # the name written as one word ("NimbusStudio").
    def keys(studios) = (Shopify::Likeness.studio_keys(studios) + Array(studios).compact.map { |studio| Imports::Names.compact(studio) }).reject(&:empty?).uniq

    def read_card(title)
      scales, words = Imports::Successors::Titles.words(title).partition { |word| word.match?(SCALE) }
      plain = words - Imports::Names::STUDIO_WORDS
      Reading.new(words: words, scales: scales, prefixes: (1..[ plain.size, STUDIO_WITHIN ].min).map { |count| plain.first(count).join })
    end

    def of?(reading, key) = key.present? && reading.prefixes.include?(key)

    # The card's words beyond the studio it begins with, the words of a
    # studio's name and the glue words.
    def beyond(reading, keys)
      studio = keys.select { |key| of?(reading, key) }.flat_map { |key| Imports::Successors::Titles.runs(reading.words, key) }
      words = (reading.words.each_index.to_a - studio).map { |index| reading.words[index] } - Imports::Names::STUDIO_WORDS - Imports::Successors::Titles::GLUE
      Rest.new(words: words, joined: words.join, long: words.select { |word| word.size >= LETTERS })
    end

    # rest: #beyond of the card for the subject's keys, where the caller has it.
    def near?(reading, subject, rest = beyond(reading, subject.keys))
      rest.words.intersect?(subject.words) ||
        subject.words.any? { |word| word.size >= LETTERS && rest.joined.include?(word) } || rest.long.any? { |word| subject.letters.include?(word) }
    end

    def fits?(reading, subject, rest = beyond(reading, subject.keys))
      subject.form? && of?(reading, subject.key) && near?(reading, subject, rest) &&
        Imports::Successors::Titles.named?(reading.words, subject.name) &&
        Imports::Successors::Titles.left(reading.words, subject.vendor, subject.name).empty? &&
        (subject.scales.empty? || reading.scales.empty? || subject.scales.sort == reading.scales.sort)
    end
  end
end
