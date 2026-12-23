module Imports
  # What the letters of a product's variants stand for, as the description
  # says it (owner, 2026-12-23, #117: "Ja, bitte bei A/B/C immer in der
  # Beschreibung dazu schreiben, um wen es sich handelt"; docs/IMPORT.md,
  # "What the letters stand for"): one line per letter, "A: Kim Dokja",
  # also where several variants share it ("Regular A" and "Exclusive A"),
  # written by code from the supplier's words and never by a model.
  #
  #   rule = Imports::VersionLines.new(variants: [ Variant.new(edition: "A", options: { "Version" => "A: Tokomaki" }), … ], description: cut)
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
  # 3. none: no line. A name is never invented.
  # A set gets a line of its own where code knows its members: "Combo: A
  # and B".
  class VersionLines
    # Part of the step's input: raise it with every change of the rule.
    VERSION = "2026-12-23.1".freeze
    LIMIT = PreparedVersionLine::LIMIT
    # The label of a set's line.
    COMBO = "Combo".freeze
    # An edition that is a set of the others: the shop's "Combo" and what
    # is named after it ("Combo (both)", "Combo (Exclusive)").
    SET = /\Acombo\b/i
    # A set's value that names its members, between them: "A+B", "A & B",
    # "A and B", "A, B and C".
    BETWEEN = /\s*(?:\+|&|,|\band\b)\s*/i
    # The word that joins the members of a set, by language: code's, never
    # a translation.
    JOINS = { "en" => "and", "de" => "und", "fr" => "et" }.freeze
    # "B (with LED)": the letter, and in the brackets what it stands for.
    BRACKETED = /\A(?<letter>[A-Za-z])\s*\((?<rest>[^()]+)\)\z/
    # "Tokomaki (B)": the words, and in the brackets their letter.
    IN_BRACKETS = /\A(?<rest>.*\S)\s*\((?<letter>[A-Za-z])\)\z/
    # "B version with LED": the letter before a filler word and more.
    BEFORE_FILLER = /\A(?<letter>[A-Za-z])\s+#{VariantReading::FILLER}\s*(?<rest>\S.*)?\z/
    # What is left at the edges once a letter and the filler words are gone.
    EDGES = /\A[\s:,;|\/\-–—]+|[\s:,;|\/\-–—]+\z/
    # A text says something only with a word of two letters: a letter or a
    # number alone is no name.
    WORD = /\p{L}{2}/

    # One active variant: the edition it holds and the supplier's option
    # values of its listing's variant, { name => text }, each without a
    # scale it states.
    Variant = Data.define(:edition, :options)
    # label: what the line explains. origin: of the prepared text
    # (PreparedFields). details: the option, the value and the lines read.
    Line = Data.define(:label, :text, :source, :origin, :details)

    class << self
      # The rule for a prepared product, from the rows as they are: its
      # active variants with the option values of their listing's variant,
      # each without a scale of the form 1:N it states (an option that is
      # nothing but a scale tells no letters apart), and the listing's
      # description as code cuts it.
      def for(prepared, product = prepared.supplier_product)
        listed = product.variants.index_by(&:variant_key)
        variants = prepared.active_variants.map do |variant|
          options = listed[variant.variant_key] ? VariantProposal.options_of(listed[variant.variant_key]) : []
          Variant.new(edition: variant.edition, options: options.to_h { |name, text| [ name, VariantReading.scale(text).last ] }.compact_blank)
        end
        new(variants: variants, description: ListingDescription.for(product))
      end

      # The letter an edition is or carries: "A" of "A", of "Regular A" and
      # of "Exclusive A" (VariantProposal::LETTER, LETTERED).
      def letter_of(edition)
        text = edition.to_s
        text.match?(VariantProposal::LETTER) ? text : text[VariantProposal::LETTERED, :letter]
      end

      def set?(edition) = edition.to_s.match?(SET)

      # The labels a product's lines are shown for, in their order: the
      # letters its editions hold, then the set where it has one. Without a
      # letter there is nothing to explain, and no label.
      def labels(editions)
        letters = editions.filter_map { |edition| letter_of(edition) }.uniq.sort
        return [] if letters.empty?

        letters + (editions.any? { |edition| set?(edition) } ? [ COMBO ] : [])
      end

      # "A and B", "A, B and C", with the language's own word.
      def sentence(members, language = "en")
        join = " #{JOINS.fetch(language.to_s, JOINS.fetch('en'))} "
        members.to_sentence(words_connector: ", ", two_words_connector: join, last_word_connector: join)
      end

      # The lines the shop gets in a language, [[label, text], …] in the
      # order of the labels: the rows (PreparedVersionLine) of the labels
      # the editions hold that have a text. A row of another label is kept
      # and not shown. The members of a set are joined by the language's
      # word unless a person wrote the line; every other text is the same
      # in every language, the supplier's words unchanged.
      def shown(rows, editions, language: "en")
        by_label = rows.index_by(&:label)
        labels(editions).filter_map do |label|
          row = by_label[label]
          next if row.nil? || row.text.blank?

          members = Array(row.details.to_h["members"]) if row.source == "letters" && !row.locked?("text")
          [ label, members.present? ? sentence(members, language) : row.text ]
        end
      end
    end

    # variants: the product's active variants (Variant). description: the
    # supplier's description as code cuts it (Imports::ListingDescription).
    def initialize(variants:, description:)
      @variants = variants
      @description = description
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

    # What the lines labelled with each letter say in the cut description:
    # what the rule reads of it, for the step's input.
    def worded = letters.index_with { |letter| @description.worded(letter) }

    def lines = @lines ||= [ *letters.filter_map { |letter| line(letter) }, set_line ].compact

    # The letters nothing says the meaning of.
    def missing = letters - lines.map(&:label)

    # Whether a text may stand as a line: short, with a word, and no line
    # the cut of the description would drop (a money amount, a currency
    # word beside a number, a price, payment, shipping, stock, a standing
    # line of the supplier).
    def passes?(text) = text.present? && text.size <= LIMIT && text.match?(WORD) && !@description.cut?(text)

    private

    def lettered = @lettered ||= @variants.select { |variant| self.class.letter_of(variant.edition) }
    def sets = @sets ||= @variants.select { |variant| self.class.set?(variant.edition) }

    def values_of(name, letter)
      lettered.select { |variant| self.class.letter_of(variant.edition) == letter }.map { |variant| variant.options[name].to_s.squish }.uniq.reject(&:empty?)
    end

    def line(letter)
      value = values[letter] or return nil
      details = { "option" => option, "value" => value }
      own = own_words(value, letter)
      return Line.new(label: letter, text: own, source: "option", origin: "supplier", details: details) if passes?(own)

      said = described(value, letter)
      return nil unless passes?(said)

      Line.new(label: letter, text: said, source: "description", origin: "supplier", details: details.merge("lines" => @description.labelled_lines(letter)))
    end

    # The value's own words. A value that states another letter than the
    # variant holds is not taken apart: nothing says which of the two the
    # words belong to. Nothing for a bare letter ("A", "Version B").
    def own_words(value, letter)
      held, rest = stated(value)
      return nil if held && held != letter

      (held ? rest : value)&.gsub(VariantReading::FILLER, " ")&.squish&.gsub(EDGES, "").presence
    end

    # The letter an option value states and the words it has beside it, or
    # nil where it states none: by a label as a line of the description has
    # it ("A: Tokomaki", "Version A - Red dress", "A ver.: Bikini";
    # ListingDescription::LABEL_FORMS), before the filler word ("A version
    # with LED"), with its words in brackets ("A (with LED)") or in
    # brackets behind them ("Tokomaki (A)"), or bare ("A", "Version B").
    def stated(value)
      match = [ *ListingDescription::LABEL_FORMS, BEFORE_FILLER, BRACKETED, IN_BRACKETS ].lazy.filter_map { |form| value.match(form) }.first
      return [ match[:letter].upcase, match[:rest] ] if match

      bare = ListingDescription.letter_of(value)
      [ bare, nil ] if bare
    end

    # The one text the description's lines labelled with the letter give,
    # where the option value itself states that letter.
    def described(value, letter)
      return nil unless stated(value)&.first == letter

      texts = @description.worded(letter).reject(&:empty?).uniq
      texts.first if texts.one?
    end

    # The set's line, where code knows its members: every set has the same
    # value of the telling option, which no letter has, and that value
    # names letters the variants hold ("A+B"), or the option has exactly
    # two lettered values.
    def set_line
      return nil if sets.empty? || option.nil?

      texts = sets.map { |variant| variant.options[option].to_s.squish }.uniq
      value = texts.first
      return nil unless texts.one? && value.present? && !values.value?(value)

      members = named(value) || (letters if letters.size == 2) or return nil
      Line.new(label: COMBO, text: self.class.sentence(members), source: "letters", origin: "derived", details: { "option" => option, "value" => value, "members" => members })
    end

    # The letters a set's value names, in the order it names them: at
    # least two, each one a letter the variants hold, none twice.
    def named(value)
      parts = value.gsub(VariantReading::FILLER, " ").squish.split(BETWEEN).map(&:upcase)
      parts if parts.size >= 2 && parts.uniq.size == parts.size && (parts - letters).empty?
    end
  end
end
