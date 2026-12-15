module Imports
  # The edition and the colour of every variant of a listing, proposed from
  # the supplier's option values and the shop's entries, in a fixed order
  # (owner, 2026-12-14; docs/IMPORT.md, "Variants"):
  #
  # 1. code reads what is an entry of the shop by its exact name
  #    (Imports::VariantReading);
  # 2. a model is asked, once per listing, about the options code does not
  #    settle (Ai::Tasks::ReadVariantOptions, which checks its answer);
  # 3. code decides what the variants get: the rules below.
  #
  # Pure: it reads the rows it is given and the shop's entries, writes
  # nothing and asks nobody. Imports::Steps::ProposeVariantValues asks the
  # model and writes the result.
  #
  # An option is one key of the supplier's options; its values are taken in
  # the supplier's order (first appearance by variant position), the options
  # in the order of their names, so that nothing moves with the order a
  # jsonb column keeps.
  class VariantProposal
    # Part of the step's input: raise it with every change of the rules.
    VERSION = "2026-12-14.1".freeze
    # The shop's lists the proposal reads: part of the step's input where
    # an option value is read. A scale that is not 1:N is read by its
    # entry's name, so the scales are among them.
    KINDS_IN_INPUT = ShopValues::KINDS
    LETTER = /\A[A-Z]\z/
    COMBO_KEYS = [ ShopValues::COMBO_EDITION, ShopValues::COMBO_COLOR ].map { |name| Shopify::References.key(name) }.freeze
    # An edition named with a letter after it: "Regular A", "Exclusive B".
    LETTERED = /\A(?<plain>.+\S)\s+(?<letter>[A-Z])\z/

    # number: the option's or the value's number as the model is shown it.
    Value = Data.define(:number, :text, :reading)
    Option = Data.define(:number, :name, :values) do
      def value(number) = values[number - 1]
      def mixed? = values.any? { |value| value.reading.edition } && values.any? { |value| value.reading.edition.nil? }
      def settled? = values.all? { |value| value.reading.read? } && (values.all? { |value| value.reading.edition } || values.all? { |value| value.reading.color })
    end
    # What one variant gets. unresolved: the option values behind a gap.
    Assignment = Data.define(:edition, :edition_origin, :color, :color_origin, :unresolved)
    # gaps: sentences of what is missing (variant_values_missing); doubts:
    # of what a person should confirm (variant_values_unconfirmed); used:
    # whether a model's answer was used; lines: what each asked value became.
    Result = Data.define(:assignments, :gaps, :doubts, :used, :lines) do
      def proposed? = used && gaps.empty? && doubts.empty?
    end

    # One value of an option as the rules see it.
    Entry = Struct.new(:option, :value, :edition, :edition_origin, :color, :color_origin, :combines, :answered, :unresolved, keyword_init: true) do
      def combination? = combines.any? || COMBO_KEYS.include?(Shopify::References.key(edition))
      def text = value.text
      def letter = value.reading.letter
    end

    # The supplier's options of a variant as the step's input names them:
    # by name, so that the order a jsonb column keeps plays no part.
    def self.options_of(variant) = variant.options.to_h.map { |name, value| [ name.to_s, value.to_s.squish ] }.sort

    attr_reader :options, :values

    # listed: the supplier's variants, in their order; prepared: the
    # prepared variants of the product, withdrawn ones included.
    def initialize(values:, listed:, prepared:)
      @values = values
      @listed = listed
      @prepared = prepared.index_by(&:variant_key)
      @all_prepared = prepared
      build
    end

    # Whether any variant has an option value that is not nothing but a
    # scale of the form 1:N. Only such a listing reads the shop's lists.
    def to_read? = @to_read

    # Options code does not settle, with a value on a variant that is
    # neither the shop's nor has both edition and colour set by a person.
    # A value every variant has is asked about too where code does not read
    # it: "Exclusive Pre-order Edition" is not taken for the regular edition
    # (AGENTS.md, rule 2).
    def asked_options
      @asked_options ||= options.reject(&:settled?).select { |option| option.values.any? { |value| open_rows(option, value).any? } }
    end

    def asked_count = asked_options.sum { |option| option.values.size }
    def too_many? = asked_count > Ai::Prompts::VariantOptions::MAX_VALUES
    def needs_model? = values.read? && asked_options.any? && !too_many?

    # An option where one value is an edition of the shop and another is
    # not (owner, 2026-12-14): the model is shown the listing's approved
    # photos for it, and nowhere else.
    def photos_wanted? = asked_options.any?(&:mixed?)

    # The values of mixed options code read as an edition: their colour may
    # come from the photos.
    def edition_values = asked_options.select(&:mixed?).flat_map { |option| option.values.select { |value| value.reading.edition }.map { |value| [ option.number, value.number ] } }

    # answer: the checked answer of Ai::Tasks::ReadVariantOptions, or nil
    # where none was asked for.
    def result(answer = nil)
      @gaps = []
      @lines = []
      @doubts = []
      @unused = {}
      @lettered = {}
      usable = answer && answer.faults.empty?
      @gaps.concat(answer.faults) if answer && !usable
      no_reading = !values.read? && options.any? { |option| option.values.any? { |value| open_rows(option, value).any? } }
      @gaps << "The shop's editions and colours have not been read: read the shop's entries again." if no_reading
      if values.read? && too_many?
        @gaps << "The options have #{asked_count} values to read, more than #{Ai::Prompts::VariantOptions::MAX_VALUES}: a person sets the variants."
      end

      entries = options.to_h { |option| [ option.number, decide(option, usable && asked_options.include?(option) ? answer.values : {}) ] }
      assignments = assign(entries)
      complete(assignments)
      if usable
        @doubts = relevant_doubts(answer.doubts, entries)
        @lines = lines(entries)
        unsure_singles(answer.doubts)
      end

      Result.new(assignments: assignments, gaps: @gaps.uniq, doubts: @doubts, used: usable ? true : false, lines: @lines)
    end

    private

    def build
      @options = []
      @rows = {}
      @to_read = false
      texts = Hash.new { |hash, name| hash[name] = [] }
      @listed.each do |variant|
        self.class.options_of(variant).each do |name, text|
          _scale, rest = VariantReading.scale(text, values.read? ? values : nil)
          @to_read ||= VariantReading.scale(text).last.present?
          next if rest.blank?

          texts[name] << rest unless texts[name].include?(rest)
          (@rows[variant.variant_key] ||= {})[name] = rest
        end
      end
      reader = VariantReading.new(values)
      texts.keys.sort.each_with_index do |name, index|
        list = texts[name].each_with_index.map do |text, position|
          reading = values.read? ? reader.call(text) : VariantReading::Value.new(edition: nil, color: nil, letter: text[VariantReading::LETTER, 1]&.upcase)
          Value.new(number: position + 1, text: text, reading: reading)
        end
        @options << Option.new(number: index + 1, name: name, values: list)
      end
      @by_name = @options.index_by(&:name)
    end

    # The keys of the listed variants that have this value and are not
    # settled: not the shop's, and not both edition and colour set by a person.
    def open_rows(option, value)
      @listed.filter_map do |variant|
        next unless @rows.dig(variant.variant_key, option.name) == value.text

        prepared = @prepared[variant.variant_key]
        variant.variant_key unless prepared && (in_shop?(prepared) || (prepared.locked?("edition") && prepared.locked?("color")))
      end
    end

    # An option with one value that every variant has tells no variant
    # apart. Code reads it, or a model is asked about it like any other; a
    # sure answer without an edition leaves the variants the regular
    # edition (#73, review of 2026-12-14).
    def single?(option) = option.values.one? && @listed.all? { |variant| @rows.dig(variant.variant_key, option.name) }

    # A value every variant has that the model was not sure of is a gap,
    # not a doubt: what it is decides the edition of every variant, and
    # nothing else of the listing tells.
    def unsure_singles(doubts)
      unsure = doubts.select do |doubt|
        doubt["kind"] == "certainty" && (option = options.detect { |candidate| candidate.number == doubt["option"] }) && single?(option)
      end
      return if unsure.empty?

      @gaps.concat(unsure.map { |doubt| "#{doubt['text']} Every variant has this value: a person sets the edition." })
      texts = unsure.map { |doubt| doubt["text"] }
      @doubts -= texts
    end

    def in_shop?(prepared) = prepared.respond_to?(:shop_variant) && prepared.shop_variant.present?

    # What each value of an option gives.
    def decide(option, answers)
      entries = option.values.map do |value|
        answer = answers[[ option.number, value.number ]]
        entry = Entry.new(option: option, value: value, combines: [], unresolved: false)
        entry.edition, entry.edition_origin = value.reading.edition, ("supplier" if value.reading.edition)
        entry.color, entry.color_origin = value.reading.color, ("supplier" if value.reading.color)
        if answer
          # Code's own reading stands whatever the answer says of it.
          entry.edition, entry.edition_origin = answer["edition"], "model" if entry.edition.nil? && answer["edition"]
          entry.color, entry.color_origin = answer["colour"], "model" if entry.color.nil? && answer["colour"]
          entry.combines = Array(answer["combines"])
        end
        entry.answered = value.reading.read? || answer.present?
        entry
      end
      combos, plain = entries.partition(&:combination?)
      used = colours(option, plain)
      combinations(option, combos, used)
      plainer(plain, used)
      editions(option, plain, used)
      entries.each { |entry| entry.unresolved = true unless entry.answered }
      entries
    end

    # A colour is used only where every value of the option that is no
    # combination has one and, where there are several, they are not all
    # the same (check 7). Otherwise the option gives no colour.
    def colours(option, plain)
      given = plain.map(&:color)
      used = plain.any? && given.all?(&:present?) && (plain.size == 1 || given.uniq.size > 1)
      unless used
        dropped = plain.select(&:color)
        @unused[option.number] = dropped.map { |entry| "#{entry.color} (\"#{entry.text}\")" } if dropped.any?
        dropped.each { |entry| entry.color = entry.color_origin = nil }
      end
      used
    end

    # A combination gets the colour "Combo (both)" where the option's
    # colours are used (owner, 2026-12-14), and the edition "Combo" where it
    # names none; both must be entries of the shop (check 8).
    def combinations(option, combos, used)
      combos.each do |entry|
        if used
          entry.color, entry.color_origin = shop_name("color", ShopValues::COMBO_COLOR, entry), "derived"
        else
          entry.color = entry.color_origin = nil
        end
        next unless entry.edition.nil? || Shopify::References.key(entry.edition) == Shopify::References.key(ShopValues::COMBO_COLOR)

        entry.edition, entry.edition_origin = shop_name("edition", ShopValues::COMBO_EDITION, entry), "derived"
      end
    end

    # A name code gives by itself, as the shop has it; a gap where it has none.
    def shop_name(kind, name, entry)
      found = values.name(kind, name)
      return found if found

      @gaps << "The shop has no #{kind == 'color' ? 'colour' : 'edition'} \"#{name}\" for \"#{entry.text}\" (#{entry.option.name}): create it in Shopify and read the shop's entries again, or set the variant."
      entry.answered = false
      nil
    end

    # "Regular A" where the colour says what A is: the plainest entry that
    # fits, "Regular", where the shop has it and the values stay apart.
    # Only for what a model named: an entry code read by its exact name
    # stays as it is.
    def plainer(plain, used)
      return unless used

      proposed = plain.map do |entry|
        match = entry.edition_origin == "model" && entry.edition.to_s.match(LETTERED)
        (match && values.name("edition", match[:plain])) || entry.edition
      end
      return unless plain.map(&:color).zip(proposed).uniq.size == plain.size

      plain.zip(proposed).each { |entry, edition| entry.edition = edition }
    end

    # The editions of an option, combinations aside (check 9): all named,
    # those; none named, none where the colours tell the values apart or
    # there is one value, else letters by code; some named and some not,
    # the one edition named where the colours tell the values apart (owner,
    # 2026-12-14: "Regular" beside "Pink"), else a person's case.
    def editions(option, plain, used)
      return if plain.empty? || plain.any? { |entry| !entry.answered }

      named = plain.select(&:edition)
      kept = kept_letters(option, plain)
      if named.size == plain.size
        nil
      elsif named.empty?
        apart = used && plain.map(&:color).uniq.size == plain.size
        letters(option, plain, kept) if !(apart || plain.one?) || kept.any?
      elsif used && named.map(&:edition).uniq.one?
        (plain - named).each { |entry| entry.edition, entry.edition_origin = named.first.edition, "derived" }
      else
        @gaps << "#{option.name}: #{named.map { |entry| "\"#{entry.text}\"" }.join(', ')} #{named.one? ? 'names an edition' : 'name editions'} of the shop, " \
                 "#{(plain - named).map { |entry| "\"#{entry.text}\"" }.join(', ')} #{(plain - named).one? ? 'does' : 'do'} not: a person sets the editions."
        (plain - named).each { |entry| entry.answered = false }
      end
    end

    # Letters by code (check 9, 10): the supplier's own where every value
    # has one and they differ; else A, B, C in the supplier's order, a
    # letter once given kept while its variant is listed, a new value taking
    # the next letter no variant of the product holds.
    def letters(option, plain, kept)
      own = plain.map(&:letter)
      if kept.empty? && own.all?(&:present?) && own.uniq.size == own.size
        plain.each { |entry| letter(entry, entry.letter, "supplier") }
        @lettered[option.number] = "as the supplier wrote them"
        return
      end

      held = @all_prepared.filter_map { |variant| variant.edition if variant.edition.to_s.match?(LETTER) } - kept.values
      free = ShopValues::LETTERS - held - kept.values
      plain.each do |entry|
        given = kept[entry.value.number] || free.shift
        letter(entry, given, "derived")
      end
      @lettered[option.number] = "in the supplier's order"
    end

    def letter(entry, letter, origin)
      found = letter && values.name("edition", letter)
      if found
        entry.edition, entry.edition_origin = found, origin
      else
        @gaps << "#{entry.option.name}: no edition of the shop fits \"#{entry.text}\", and the shop has no edition \"#{letter || 'beyond Z'}\" to letter it with: create it in Shopify and read the shop's entries again, or set the variant."
        entry.answered = false
      end
    end

    # { value number => the letter code gave it before }: from a listed
    # variant with the value whose edition is such a letter (origin
    # derived). Like the release date and the surcharge, it is kept.
    def kept_letters(option, plain)
      plain.each_with_object({}) do |entry, kept|
        @listed.each do |variant|
          next unless @rows.dig(variant.variant_key, option.name) == entry.text

          prepared = @prepared[variant.variant_key]
          next unless prepared && prepared.origin_of("edition") == "derived" && prepared.edition.to_s.match?(LETTER)

          kept[entry.value.number] ||= prepared.edition
        end
      end
    end

    # One edition and one colour per variant (check 11). A variant no
    # option gives an edition is the regular edition, unless a value of it
    # is unresolved: then its edition is not known.
    def assign(entries)
      @listed.each_with_object({}) do |variant, result|
        given = @rows.fetch(variant.variant_key, {}).map { |name, text| entries.fetch(@by_name.fetch(name).number).detect { |entry| entry.text == text } }
        unresolved = given.select(&:unresolved).map { |entry| { "name" => entry.option.name, "value" => entry.text } }
        editions = given.select(&:edition)
        colours = given.select(&:color)
        label = variant.name.presence || variant.variant_key
        if editions.size > 1
          @gaps << "Variant \"#{label}\": #{editions.map { |entry| entry.option.name }.join(' and ')} each give an edition; a variant has one."
        end
        @gaps << "Variant \"#{label}\": #{colours.map { |entry| entry.option.name }.join(' and ')} each give a colour; a variant has one." if colours.size > 1
        edition = editions.one? ? editions.first : nil
        colour = colours.one? ? colours.first : nil
        default = default_edition(label) if editions.empty? && unresolved.empty?
        result[variant.variant_key] = Assignment.new(
          edition: edition&.edition || default, edition_origin: edition ? edition.edition_origin : ("derived" if default),
          color: colour&.color, color_origin: colour&.color_origin, unresolved: unresolved
        )
      end
    end

    # "Regular", as the shop has it where the listing reads the shop's
    # lists; as it always was where it does not.
    def default_edition(label)
      return ShopValues::DEFAULT_EDITION unless to_read? && values.read?

      values.name("edition", ShopValues::DEFAULT_EDITION).tap do |name|
        @gaps << "Variant \"#{label}\": the shop has no edition \"#{ShopValues::DEFAULT_EDITION}\"." unless name
      end
    end

    # Complete and distinct (check 12), over the listed variants that are
    # not excluded, with a person's values and those of a variant the shop
    # has as they are: edition, colour and scale each there for all of them
    # or for none, and no two alike.
    def complete(assignments)
      rows = @listed.filter_map do |variant|
        prepared = @prepared[variant.variant_key]
        next if prepared&.excluded?

        proposed = assignments.fetch(variant.variant_key)
        values = {
          "edition" => final(prepared, "edition", proposed.edition), "color" => final(prepared, "color", proposed.color), "scale" => prepared&.scale.presence
        }
        [ variant.name.presence || variant.variant_key, values ]
      end
      return if rows.size < 2

      { "edition" => "edition", "color" => "colour", "scale" => "scale" }.each do |field, word|
        missing = rows.select { |_label, values| values[field].blank? }
        next if missing.empty? || missing.size == rows.size

        @gaps << "#{missing.map { |label, _| "\"#{label}\"" }.join(', ')} #{missing.one? ? 'has' : 'have'} no #{word}, which other variants have."
      end
      rows.group_by { |_label, values| values.values }.each_value do |alike|
        next if alike.size < 2

        @gaps << "#{alike.map { |label, _| "\"#{label}\"" }.join(' and ')} would be alike: #{alike.first.last.values.compact.join(' / ').presence || 'nothing tells them apart'}."
      end
    end

    # What a variant ends up with: a person's value, the value a variant of
    # the shop has, or the proposal.
    def final(prepared, field, proposed)
      return proposed unless prepared
      return prepared.public_send(field).presence if prepared.locked?(field) || in_shop?(prepared)

      proposed
    end

    # A colour doubt counts only where the colour is used.
    def relevant_doubts(doubts, entries)
      doubts.select do |doubt|
        next true unless doubt["kind"] == "colour"

        entry = entries.fetch(doubt["option"], []).detect { |candidate| candidate.value.number == doubt["value"] }
        entry&.color.present? && entry.color_origin == "model"
      end.map { |doubt| doubt["text"] }.uniq
    end

    # What each asked value became, for the note and the doubt.
    def lines(entries)
      asked_options.map do |option|
        parts = entries.fetch(option.number).map do |entry|
          became = [ ("edition #{entry.edition}" if entry.edition), ("colour #{entry.color}" if entry.color) ].compact
          "\"#{entry.text}\" → #{became.any? ? became.join(', ') : 'nothing'}"
        end
        extra = []
        extra << "no edition of the shop fits, lettered #{@lettered[option.number]}" if @lettered.key?(option.number)
        extra << "the colours were not used: #{@unused[option.number].join(', ')}" if @unused.key?(option.number)
        "#{option.name}: #{parts.join(', ')}#{"; #{extra.join('; ')}" if extra.any?}"
      end
    end
  end
end
