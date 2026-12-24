module Imports
  # The edition and the colour of every variant of a listing, proposed from
  # the supplier's option values and the shop's entries, in a fixed order
  # (owner, 2026-12-14; docs/IMPORT.md, "Variants"):
  #
  # 1. code reads what is an entry of the shop by its exact name
  #    (Imports::VariantReading);
  # 2. a model is asked, once per listing, about the options code does not
  #    settle (Ai::Tasks::ReadVariantOptions, which checks its answer), and
  #    for an option of versions about what each contains in the photos
  #    (owner, 2026-12-15, #79; Imports::VariantScope), with the supplier's
  #    description as evidence (owner, 2026-12-21, #96);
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
    VERSION = "2026-12-23.2".freeze
    # The rule before two options that both give an edition were put
    # together (#116): a record taken with it holds while what it read is
    # the same, except for a product not in the shop that waits for a person
    # because of its variants and that code now reads by itself
    # (Steps::ProposeVariantValues#alternate_fingerprints).
    VERSION_BEFORE_PAIR = "2026-12-23.1".freeze
    # The rule before the photos could name an entry or the colours and
    # letters held without a person (#101): a record taken with it holds
    # while what it read is the same, except for a product that waits for a
    # person and has an option of versions that holds nothing.
    VERSION_BEFORE_ORDER = "2026-12-21.1".freeze
    # The rule before the supplier's description was evidence (#96): a
    # record taken with it holds while what it read is the same, except
    # for a product that waits for a person because of the variants and
    # whose description leaves a line (Steps::ProposeVariantValues#
    # alternate_fingerprints).
    VERSION_BEFORE_DESCRIPTION = "2026-12-15.1".freeze
    # The rule before the photos were compared (#79): a record taken with it
    # holds while what it read is the same (Steps::ProposeVariantValues#
    # alternate_fingerprints), so that the change made nothing due.
    VERSION_BEFORE_SCOPE = "2026-12-14.1".freeze
    # The shop's lists the proposal reads: part of the step's input where
    # an option value is read. A scale that is not 1:N is read by its
    # entry's name, so the scales are among them.
    KINDS_IN_INPUT = ShopValues::KINDS
    LETTER = /\A[A-Z]\z/
    COMBO_KEYS = [ ShopValues::COMBO_EDITION, ShopValues::COMBO_COLOR ].map { |name| Shopify::References.key(name) }.freeze
    # The editions that name a version's scope, by key: where the words are
    # read as one of them, the words stand (#79).
    SCOPE_KEYS = ShopValues::SCOPE_EDITIONS_BY_COUNT.fetch(3).map { |name| Shopify::References.key(name) }.freeze
    # An edition named with a letter after it: "Regular A", "Exclusive B".
    LETTERED = /\A(?<plain>.+\S)\s+(?<letter>[A-Z])\z/
    # The supplier's own short words for a version's scope, as the
    # successor titles compare them (Successors::Titles::EQUAL: DX is
    # Deluxe, EX is Exclusive), and Reg. A closed list: a word is added with
    # an example in the spec (review of #79, F1).
    SCOPE_ABBREVIATIONS = Successors::Titles::EQUAL.merge("reg" => "regular").freeze
    # Words with which a supplier names the scope of a version itself
    # (Regular, Deluxe, Exclusive, their spellings and abbreviations): such
    # an option is not compared in the photos, the words win. A model's
    # reading of other words as one of them is no such word.
    SCOPE_WORDS = ([ ShopValues::DEFAULT_EDITION, *ShopValues::SCOPE_EDITIONS ].map(&:downcase) + ShopValues::EDITION_SPELLINGS.keys + SCOPE_ABBREVIATIONS.keys).uniq.freeze
    # An option of versions has two or three values that are no set, and at
    # most one set beside them (review of #79, F2): four versions are read
    # as before.
    VERSION_VALUES = VariantScope::COUNTS
    # A value code takes for a set of the others before a model is asked:
    # the shop's Combo by its name, or words that join versions.
    SET = /\+|(?<![a-z])(?:set|combo|bundle|both)(?![a-z])/i

    # number: the option's or the value's number as the model is shown it.
    Value = Data.define(:number, :text, :reading)
    Option = Data.define(:number, :name, :values) do
      def value(number) = values[number - 1]
      def mixed? = values.any? { |value| value.reading.edition } && values.any? { |value| value.reading.edition.nil? }
      def settled? = values.all? { |value| value.reading.read? } && (values.all? { |value| value.reading.edition } || values.all? { |value| value.reading.color })
    end
    # What one variant gets. unresolved: the option values behind a gap.
    # kept: nothing of it is written, the variant keeps what it holds (a
    # pair that lacks an entry of the shop is for all variants or for none).
    Assignment = Data.define(:edition, :edition_origin, :color, :color_origin, :unresolved, :kept) do
      def initialize(edition:, edition_origin:, color:, color_origin:, unresolved:, kept: false) = super
    end
    # gaps: sentences of what is missing (variant_values_missing); doubts:
    # of what a person should confirm (variant_values_unconfirmed); used:
    # whether a model's answer was used; lines: what each asked value
    # became, and for a compared option what the photos showed; worded:
    # whether code read the supplier's wording of its versions in the
    # description (#96, BB), which the note names too; doubted: the keys of
    # the variants a doubt is about, unseen: those of them the doubts do not
    # name, because the variant is left out or no longer listed (#101);
    # paired: whether two options were put together by code (#116).
    Result = Data.define(:assignments, :gaps, :doubts, :used, :lines, :worded, :doubted, :unseen, :paired) do
      def initialize(assignments:, gaps:, doubts:, used:, lines:, worded: false, doubted: [], unseen: [], paired: false) = super
      def proposed? = (used || worded || paired) && gaps.empty? && doubts.empty?
    end
    # Two options read as a tier and a which-one (Imports::VariantPair):
    # letters: { value of the which-one option => its letter }; wanted:
    # { variant key => the names the two values
    # give it, as the shop may have them (VariantPair.names) }, nil where
    # the value takes no letter; lettered: how.
    # fault: why no letter is given (what the variants hold disagrees), nil
    # otherwise.
    Pairing = Data.define(:pair, :letters, :wanted, :lettered, :fault)

    # One value of an option as the rules see it.
    Entry = Struct.new(:option, :value, :edition, :edition_origin, :color, :color_origin, :combines, :answered, :unresolved, :holds, keyword_init: true) do
      def combination? = combines.any? || COMBO_KEYS.include?(Shopify::References.key(edition))
      def text = value.text
      def letter = value.reading.letter
      def number = value.number
      # Whether this run took the field from the model: not what a variant
      # held and nobody doubted, nor what stayed because the run did not
      # say it (holds: { "color" => :confirmed or :kept }).
      def taken?(field, doubted)
        public_send(:"#{field}_origin") == "model" && (holds.to_h[field].nil? || (doubted && holds[field] == :confirmed))
      end
    end
    # What the answer says of the versions of a compared option: the
    # description of each plain entry, in their order; whether they are told
    # apart (VariantScope); what the photos may name for them (#101,
    # VariantDifference).
    Comparison = Data.define(:versions, :verdict, :difference)

    # The supplier's options of a variant as the step's input names them:
    # by name, so that the order a jsonb column keeps plays no part.
    def self.options_of(variant) = variant.options.to_h.map { |name, value| [ name.to_s, value.to_s.squish ] }.sort

    attr_reader :options, :values

    # listed: the supplier's variants, in their order; prepared: the
    # prepared variants of the product, withdrawn ones included.
    # description: the supplier's description as code cut it
    # (Imports::ListingDescription), for the supplier's own wording of its
    # versions (owner, 2026-12-21, #96); nil where there is none. labels:
    # whether a supplier's letter before a value is filler (#96, BB); false
    # reads the values as before, for the step's earlier shapes. doubted:
    # the keys of the variants an open doubt is about, or true for all.
    # title: the listing's, for two options that both give an edition
    # (#116); pairs: false reads them one by one as before, for the step's
    # earlier shapes.
    def initialize(values:, listed:, prepared:, description: nil, labels: true, doubted: [], title: nil, pairs: true)
      @title = title
      @pairs = pairs
      @description = description
      @doubted = doubted
      @labels = labels
      @values = values
      @listed = listed
      @prepared = prepared.index_by(&:variant_key)
      @all_prepared = prepared
      @compare = false
      @unseen = false
      build
    end

    # Whether any variant has an option value that is not nothing but a
    # scale of the form 1:N. Only such a listing reads the shop's lists.
    def to_read? = @to_read

    # Options code does not settle, with a value on a variant that is
    # neither the shop's nor has both edition and colour set by a person.
    # A value every variant has is asked about too where code does not read
    # it: "Exclusive Pre-order Edition" is not taken for the regular edition
    # (AGENTS.md, rule 2). An option whose versions are compared in the
    # photos is asked about, also where code reads every value: a letter
    # settles nothing about what a version contains (#79).
    def asked_options
      @asked_options ||= by_pair? ? [] : options.select { |option| (!option.settled? || compared_options.include?(option)) && !worded_settles?(option) && open?(option) }
    end

    # Two options that both give an edition, read by code as a tier and a
    # which-one and put together (owner, 2026-12-23, #116;
    # Imports::VariantPair): both count as settled, nobody is asked about
    # them and nothing is compared in the photos. A first proposal: not
    # where a listed variant is the shop's, holds an edition or a colour
    # the rule did not give it (a person's value and the regular edition it
    # got because no option gave one aside), or a doubt is open; the
    # listing is then read as before.
    def paired? = pairing.present?

    # The pair gave variants of the listing their names on an earlier run,
    # and the two options are not read together now (the supplier added a
    # value nothing shows to be a figure, or a third option, or withdrew
    # the figures and left the set; a variant is the shop's meanwhile):
    # what every variant holds stays, nobody is asked, and a variant without
    # an edition is a person's to set. Known by the names themselves: a
    # variant of the product, listed or withdrawn, holds a tier with a
    # letter that code gave, which only the pair gives ("Regular A" as an
    # option value is the supplier's word and has that origin), and a
    # listed one holds a name of the pair's. A `Combo` alone is no sign of
    # it: code gives that for the set of one option too.
    def pair_stands?
      return @pair_stands if defined?(@pair_stands)

      @pair_stands = @pairs && values.read? && !paired? && !doubt_open? &&
                     @all_prepared.any? { |prepared| pair_name?(prepared) && VariantPair.letter_of(prepared.edition) } &&
                     @listed.any? { |variant| (prepared = @prepared[variant.variant_key]) && pair_name?(prepared) }
    end

    # The two options would be put together but for an edition or a colour
    # a variant holds from an earlier run, which stays (a letter that was
    # given does not move): for the free count (Imports::VariantEvidence).
    def pair_held?
      pairing
      @pair_held == true
    end

    def by_pair? = paired? || pair_stands?

    # The two options as the words alone read them, a tier and a which-one,
    # whatever the variants hold; nil where they are not read so. For the
    # lines that say what the letters stand for (Imports::VersionLines).
    def word_pair = (pair_of_words if @pairs && values.read? && options.size > 1 && pair_of_words.read?)

    # The names of the two options, the tier first.
    def pair_names = paired? ? [ pairing.pair.tier, pairing.pair.which ] : []

    def asked_count = asked_options.sum { |option| option.values.size }
    def too_many? = asked_count > Ai::Prompts::VariantOptions::MAX_VALUES
    def needs_model? = values.read? && asked_options.any? && !too_many?

    # An option where one value is an edition of the shop and another is
    # not (owner, 2026-12-14), and an option whose versions are compared
    # (owner, 2026-12-15): the model is shown the listing's approved photos
    # for them, and nowhere else.
    def photos_wanted? = asked_options.any?(&:mixed?) || compared_options.any?

    # An option of versions (owner, 2026-12-15, #79), by code's reading
    # alone: two or three values that are no set, and at most one set
    # beside them (review of #79, F2); at least one a
    # letter ("A") or a value code does not read ("A: Tokomaki"; "A:
    # Regular" is read as Regular, the letter is filler: owner, 2026-12-21,
    # on #96); none worded Regular, Deluxe or Exclusive by the supplier, or
    # a spelling of one; not every value a colour. Where the supplier writes
    # the shop's entries exactly ("No LED" / "With LED"), nothing is
    # compared (the owner's decision 1).
    def version_options
      @version_options ||= values.read? && !by_pair? ? options.select { |option| version_option?(option) } : []
    end

    # The options of versions none of whose listed variants is the shop's,
    # has an edition a person set, or holds an edition or a colour of a
    # model's already: the comparison is a first proposal, and what a
    # variant holds stays.
    # An option the supplier's description words (#96) is not compared:
    # the words stand.
    def pending_options = @pending_options ||= version_options.reject { |option| held?(option) || worded.key?(option.number) }

    # The supplier's wording of its versions in the description, read by
    # code (owner, 2026-12-21, #96, BB): { option number => { value number
    # => [edition, line numbers] } } for the options of versions that are
    # not held and each of whose versions (sets aside) is labelled in a
    # line of the description ("A: Regular version") whose rest, after the
    # filler words, is exactly an edition of the shop, no letter and no
    # combination, each version a different one. A line with more words
    # ("B: Deluxe version with LED base") is not read; a letter labelled in
    # two lines that read differently is not read. What a model reads in
    # the description is a claim, never this.
    def worded
      @worded ||= version_options.reject { |option| holds_editions?(option) }.filter_map do |option|
        editions = worded_editions(option)
        [ option.number, editions ] if editions
      end.to_h
    end

    # Whether the pending options are compared: the step says so once the
    # content review succeeded and left approved photos. unseen: whether a
    # photo of the listing waits for a person's decision: then versions the
    # photos did not tell apart get no letter (#101).
    def compare!(photos, unseen: false)
      @compare = photos ? true : false
      @unseen = unseen
      @asked_options = nil
      self
    end

    def compared_options = @compare ? pending_options : []

    # What the input names, whatever is held or compared: the options asked
    # about by their words alone, as before the photos were compared.
    def asked_by_words = by_pair? ? [] : options.select { |option| !option.settled? && open?(option) }
    def needs_model_by_words? = values.read? && asked_by_words.any? && asked_by_words.sum { |option| option.values.size } <= Ai::Prompts::VariantOptions::MAX_VALUES
    def mixed_by_words? = asked_by_words.any?(&:mixed?)

    # Whether the supplier's description is read (#96): for a listing a
    # model would be asked about by its words, or with an option of versions
    # by its values alone that has an open value. Not for a listing code
    # settles otherwise, and not for one whose variants are all the shop's.
    def reads_description? = needs_model_by_words? || version_options.any? { |option| open?(option) }

    # The values of mixed options code read as an edition: their colour may
    # come from the photos. Not a bare letter of a compared option: it names
    # no edition, and the colours the photos show of the versions are asked
    # for apart (#101).
    def edition_values
      asked_options.select(&:mixed?).flat_map do |option|
        named = option.values.select { |value| value.reading.edition }
        named = named.reject { |value| letter?(value) } if compared_options.include?(option)
        named.map { |value| [ option.number, value.number ] }
      end
    end

    # answer: the checked answer of Ai::Tasks::ReadVariantOptions, or nil
    # where none was asked for.
    def result(answer = nil)
      return pair_result if paired?
      return standing_result if pair_stands?

      @gaps = []
      @lines = []
      @doubts = []
      @unused = {}
      @lettered = {}
      @scoped = {}
      # Compared options: what the photos named and was used, and what was
      # not (#101).
      @shown = {}
      @not_used = {}
      @shown_colours = []
      # What an open doubt is about and this run did not say again, and the
      # variants of each doubt, by its sentence.
      @unconfirmed = []
      @unseen_doubts = withdrawn_in_doubt
      @doubted_keys = Hash.new { |hash, text| hash[text] = [] }
      # Whether the question carried lines of the supplier's description:
      # the sentences then name both sources.
      @described = answer.respond_to?(:description) && answer.description.to_i.positive?
      usable = answer && answer.faults.empty?
      @unwritten = usable ? answer.doubts.select { |doubt| doubt["kind"] == "colour" }.map { |doubt| [ doubt["option"], doubt["value"] ] } : []
      @gaps.concat(answer.faults) if answer && !usable
      no_reading = !values.read? && options.any? { |option| option.values.any? { |value| open_rows(option, value).any? } }
      @gaps << "The shop's editions and colours have not been read: read the shop's entries again." if no_reading
      if values.read? && too_many? && !asked_of_nobody?
        @gaps << "The options have #{asked_count} values to read, more than #{Ai::Prompts::VariantOptions::MAX_VALUES}: a person sets the variants."
      end

      entries = options.to_h do |option|
        asked = usable && asked_options.include?(option)
        described = asked && compared_options.include?(option) ? answer.versions.fetch(option.number, nil) : nil
        list = decide(option, asked ? answer.values : {}, described)
        # Versions that were to be compared get no edition from the words
        # where nothing of an answer is used, or none was asked for: no
        # letter is given meanwhile.
        withhold(list) if !usable && compared_options.include?(option)
        [ option.number, list ]
      end
      assignments = assign(entries)
      # Why two options were not put together: where each gives an edition,
      # and where they were read as a tier and a which-one, or nearly, and
      # the listing waits anyway with a variant that is not a person's.
      whole = VariantCompleteness.gaps(outcome(assignments))
      near = @pair_near && (@gaps + whole).any? && @listed.any? { |variant| !own_value?(@prepared[variant.variant_key], "edition") }
      @gaps << VariantPair.not_combined(options.map(&:name), @pair_why) if @pair_why && (@crowded || near)
      @gaps.concat(whole)
      if usable
        @doubts = relevant_doubts(answer, entries)
        @lines = lines(entries)
        unsure_singles(answer.doubts, entries)
      end
      @doubts = (@doubts + @unconfirmed).uniq
      @lines = lines(entries, options) if @unconfirmed.any? && @lines.empty?
      worded_options = options.select { |option| worded.key?(option.number) && !asked_options.include?(option) }
      @lines |= lines(entries, worded_options) if worded_options.any?

      @gaps.clear if set_by_people?(assignments)

      Result.new(assignments: assignments, gaps: @gaps.uniq, doubts: @doubts, used: usable ? true : false, lines: @lines, worded: worded_options.any?,
                 doubted: @doubts.flat_map { |text| @doubted_keys[text] } | @unseen_doubts, unseen: @unseen_doubts)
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
      reader = VariantReading.new(values, labels: @labels)
      earlier = VariantReading.new(values, labels: false)
      @unlabelled = []
      texts.keys.sort.each_with_index do |name, index|
        option = Option.new(number: index + 1, name: name, values: read(texts[name], reader))
        if @labels && values.read?
          before = read(texts[name], earlier)
          if before.map(&:reading) != option.values.map(&:reading) && holds_otherwise?(option)
            option = Option.new(number: option.number, name: name, values: before)
            @unlabelled << option.number
          end
        end
        @options << option
      end
      @by_name = @options.index_by(&:name)
    end

    # The two options as a tier and a which-one, with the letters and the
    # names they give; nil where they are not put together, and
    # @pair_why says why where the two are not put together.
    def pairing
      return @pairing if defined?(@pairing)

      @pairing = @pairs && values.read? && options.size > 1 && !doubt_open? ? pair_reading : nil
    end

    def doubt_open? = @doubted == true || @doubted.any?

    def pair_of_words
      @pair_of_words ||= VariantPair.new(options: options.map { |option| [ option.name, option.values.map(&:text) ] }, title: @title, values: values)
    end

    def pair_reading
      pair = pair_of_words
      # Whether the reason is worth a person's reading where the listing
      # waits: the two were read as a tier and a which-one, or nearly.
      @pair_near = pair.read? || pair.near?
      return refuse_pair(pair.why) unless pair.read?

      lacking = @listed.reject { |variant| @rows.fetch(variant.variant_key, {}).size == options.size }
      if lacking.any?
        return refuse_pair("#{lacking.map { |variant| "the variant \"#{variant.name.presence || variant.variant_key}\"" }.to_sentence} #{lacking.one? ? 'has' : 'have'} " \
                           "a value for only one of the two")
      end
      held = held_apart and return refuse_pair(held)

      letters, lettered, fault = pair_letters(pair)
      crossed = pair_crossing(pair, letters) || pair_contradicted(pair, letters) and return refuse_pair(crossed)

      wanted = @listed.to_h do |variant|
        row = @rows.fetch(variant.variant_key)
        text = row.fetch(pair.which)
        names = VariantPair.names(pair.tier_of(row.fetch(pair.tier)), letter: letters[text]) if pair.set?(text) || letters[text]
        [ variant.variant_key, names ]
      end
      Pairing.new(pair: pair, letters: letters, wanted: wanted, lettered: lettered, fault: fault)
    end

    def refuse_pair(why)
      @pair_why = why
      nil
    end

    # Why a first proposal must not be made, or nil: a listed variant is
    # the shop's, or holds an edition or a colour the pair did not give it.
    # Not a person's value, which stays on its variant whatever is
    # proposed; not one they handed back; not the regular edition a variant
    # got because no option gave one; and not a name of the rule's own,
    # which is read anew from the supplier's words.
    def held_apart
      @listed.each do |variant|
        prepared = @prepared[variant.variant_key] or next
        called = "the variant \"#{variant.name.presence || variant.variant_key}\""
        return "#{called} is in the shop already" if in_shop?(prepared)

        field = %w[edition color].detect { |name| foreign?(prepared, name) } or next
        @pair_held = true
        return "#{called} already has the #{FIELD_WORDS.fetch(field)} \"#{prepared.public_send(field)}\" from an earlier run, which this rule does not replace"
      end
      nil
    end

    FIELD_WORDS = { "edition" => "edition", "color" => "colour" }.freeze
    private_constant :FIELD_WORDS

    def foreign?(prepared, field)
      value, origin = prepared.public_send(field), prepared.origin_of(field)
      # A person's value has that origin, locked or handed back.
      return false if value.blank? || origin == "manual"
      return true if field == "color"

      !default_edition?(prepared) && !pair_name?(prepared)
    end

    # A name the pair gave: code's, and one of those it can give.
    def pair_name?(prepared) = prepared.origin_of("edition") == "derived" && VariantPair.own_keys.include?(Shopify::References.key(prepared.edition))

    # A person set the variant's edition, and it is not empty.
    def set_edition?(prepared) = prepared.present? && prepared.locked?("edition") && prepared.edition.present?

    # The letters of the values that are no set, as the letters of an
    # option are given (checks 9 and 10): the supplier's own where the
    # values state them (every value or none, each another:
    # Imports::VariantPair); else A, B, C in the supplier's order, a new
    # value taking the next letter no variant of the product holds. The
    # letter belongs to the value: what a variant with the value holds
    # fixes it, a name the pair gave and a person's edition alike, where
    # that is a tier with a letter or a bare letter. Where two variants of
    # a value hold different letters, two values the same, or a value
    # holds another letter than the supplier writes, no letter is given
    # and the rest waits for a person (the fault), unless nothing is left
    # for the rule to give. A value whose edition a person set for every
    # variant with it, and that fixes no letter, takes none.
    # [ letters, how, fault ].
    def pair_letters(pair)
      which = @by_name.fetch(pair.which)
      texts = which.values.map(&:text).reject { |text| pair.set?(text) }
      held = texts.index_with { |text| holders(which).filter_map { |value, prepared| letter_held(prepared) if value == text }.uniq }
      fault = letters_fault(pair, texts, held) if @listed.any? { |variant| !own_value?(@prepared[variant.variant_key], "edition") }
      return [ {}, "not at all", fault ] if fault

      kept = held.transform_values(&:first).compact
      texts = texts.reject { |text| !kept.key?(text) && holders(which).select { |value, _prepared| value == text }.all? { |_value, prepared| set_edition?(prepared) } }
      own = texts.map { |text| pair.letter(text) }
      return [ texts.zip(own).to_h, "as the supplier wrote them" ] if own.any?

      taken = @all_prepared.filter_map { |variant| variant.edition.to_s[LETTER] || VariantPair.letter_of(variant.edition) }
      free = ShopValues::LETTERS - taken - kept.values
      [ texts.to_h { |text| [ text, kept[text] || free.shift ] }, "in the supplier's order" ]
    end

    # A letter code gives a value in the supplier's order must not differ
    # from one the value may state itself, in the wider reading of check 10
    # ("Type B", "Type-B", "B-Yoo", "Mr. X", "C.C."): whether that is the supplier's
    # lettering or part of a name is not sure, and the listing a person's
    # (#101: no letter by code that differs from one the value states). Not
    # for a value a variant's edition fixes the letter of: a name the rule
    # gave before, or a person's word.
    def pair_crossing(pair, letters)
      which = @by_name.fetch(pair.which)
      text = letters.keys.detect do |value|
        (stated_letters(value) - [ letters[value] ]).any? && holders(which).none? { |held, prepared| held == value && letter_held(prepared) }
      end
      return nil unless text

      own = (stated_letters(text) - [ letters[text] ]).to_sentence(two_words_connector: " or ", last_word_connector: " or ")
      "\"#{text}\" (#{pair.which}) would get the letter #{letters[text]} here, and may state the letter #{own} itself: " \
        "whether that is the supplier's lettering or part of a name cannot be told"
    end

    # The supplier's description letters the figures itself where a line
    # begins with a letter and says nothing but the name of a value ("A:
    # Kim Dokja"): where code would give that value another letter, the
    # listing is a person's. Not for a value a variant's edition fixes the
    # letter of, and not for a bare letter, which names nothing.
    def pair_contradicted(pair, letters)
      return nil unless @description&.any?

      which = @by_name.fetch(pair.which)
      letters.each do |text, letter|
        name = VariantPair.words(text.sub(VariantPair::LABEL, ""))
        next if letter.nil? || name.join.size < 2 || holders(which).any? { |held, prepared| held == text && letter_held(prepared) }

        other = (@description.labels - [ letter ]).detect { |label| @description.worded(label).any? { |rest| VariantPair.words(rest) == name } }
        return "\"#{text}\" (#{pair.which}) would get the letter #{letter} here, and the supplier's description letters it #{other}" if other
      end
      nil
    end

    # The letter a variant's edition fixes for its value: of a name the
    # pair gave, or of a person's edition that is such a name or a bare
    # letter.
    def letter_held(prepared)
      return unless prepared && (pair_name?(prepared) || set_edition?(prepared))

      VariantPair.letter_of(prepared.edition) || prepared.edition[LETTER]
    end

    def letters_fault(pair, texts, held)
      text, letters = held.detect { |_text, letters| letters.size > 1 }
      return "the variants with \"#{text}\" (#{pair.which}) have editions with different letters (#{letters.sort.to_sentence})" if text

      same = held.select { |_text, letters| letters.any? }.group_by { |_text, letters| letters.first }.values.detect { |group| group.size > 1 }
      return "#{same.map { |text, _letters| "\"#{text}\"" }.to_sentence} (#{pair.which}) have editions with the same letter (#{held.fetch(same.first.first).first})" if same

      text = texts.detect { |value| held.fetch(value).any? && ![ nil, held.fetch(value).first ].include?(pair.letter(value)) }
      "\"#{text}\" (#{pair.which}) has an edition with the letter #{held.fetch(text).first}, and the supplier writes #{pair.letter(text)}" if text
    end

    # What the pair gives every variant (#116): the tier with the letter, or
    # the set's name, each an entry of the latest reading; for all variants
    # or for none. Where an entry is missing, nothing is written, every
    # variant keeps what it holds, and the gap names the variant, what is
    # missing and what to do. No colour comes from the pair.
    def pair_result
      pair = pairing.pair
      found = pairing.wanted.transform_values { |names| names&.lazy&.filter_map { |name| values.name("edition", name) }&.first }
      @gaps = pairing.fault ? [ pair_disagrees ] : pair_missing(pair, found)
      @gaps << together if @gaps.any? && !pairing.fault
      assignments = @listed.to_h do |variant|
        key = variant.variant_key
        behind = @gaps.any? ? @rows.fetch(key).map { |name, text| { "name" => name, "value" => text } } : []
        # No name without a gap: a value whose every variant has a person's edition.
        kept = @gaps.any? || found[key].nil?
        [ key, Assignment.new(edition: found[key], edition_origin: ("derived" if found[key]), color: nil, color_origin: nil, unresolved: behind, kept: kept) ]
      end
      complete(assignments) if @gaps.empty?
      Result.new(assignments: assignments, gaps: @gaps.uniq, doubts: [], used: false, lines: pair_lines(pair, found), paired: true)
    end

    def pair_disagrees
      "The editions of this listing's variants do not agree on a letter: #{pairing.fault}. " \
        "Set the editions so that every value of \"#{pairing.pair.which}\" has one letter of its own (\"Regular A\" and \"Exclusive A\" for the first, B for the second), " \
        "or set the edition of every variant yourself. Until then every variant keeps what it has."
    end

    # All variants or none, said as it is: whether the others hold editions.
    def together
      holding = @listed.any? { |variant| @prepared[variant.variant_key]&.edition.present? }
      "The variants of this listing get these editions together: until then #{holding ? 'every variant keeps what it has' : 'none has one'}."
    end

    # The pair stands (pair_stands?): every variant keeps what it holds,
    # and a variant that holds no edition is named, with why the options
    # were not put together for it and what to do.
    def standing_result
      @gaps = []
      bare = @listed.select { |variant| @prepared[variant.variant_key]&.edition.blank? && !own_value?(@prepared[variant.variant_key], "edition") }
      assignments = @listed.to_h do |variant|
        prepared = @prepared[variant.variant_key]
        behind = bare.include?(variant) ? @rows.fetch(variant.variant_key, {}).map { |name, text| { "name" => name, "value" => text } } : []
        [ variant.variant_key, Assignment.new(edition: prepared&.edition, edition_origin: nil, color: prepared&.color, color_origin: nil, unresolved: behind, kept: true) ]
      end
      # Check 12 would say of the bare variants what the sentence says.
      bare.any? ? @gaps << standing_gap(bare) : complete(assignments)
      Result.new(assignments: assignments, gaps: @gaps.uniq, doubts: [], used: false, lines: [])
    end

    def standing_gap(bare)
      labels = bare.map { |variant| "\"#{variant.name.presence || variant.variant_key}\"" }
      "#{labels.one? ? "The variant #{labels.first} has" : "The variants #{labels.to_sentence} have"} no edition yet. " \
        "The other variants got theirs from two options of the listing put together, which was not done this time#{@pair_why ? ": #{@pair_why}" : ''}. " \
        "Set the edition of #{labels.one? ? 'this variant' : 'these variants'} yourself; the others keep theirs."
    end

    # A name the shop lacks, for every variant that is to get it: not one
    # whose edition a person set, nor one that is left out for its price.
    def pair_missing(pair, found)
      lacking = @listed.select { |variant| found[variant.variant_key].nil? && !own_value?(@prepared[variant.variant_key], "edition") }
      lacking.group_by { |variant| pairing.wanted[variant.variant_key]&.first }.map do |name, variants|
        labels = variants.map { |variant| "\"#{variant.name.presence || variant.variant_key}\"" }
        named = "the #{labels.one? ? 'variant' : 'variants'} #{labels.to_sentence}"
        row = @rows.fetch(variants.first.variant_key)
        next "The shop's letters A to Z are used up before \"#{row.fetch(pair.which)}\" (#{pair.which}): set the edition of #{named} yourself." if name.nil?

        "The shop has no edition \"#{name}\", which #{named} would get (\"#{row.fetch(pair.which)}\" with \"#{row.fetch(pair.tier)}\"). " \
          "Create the edition \"#{name}\" in Shopify and read the shop's entries again, or set the edition of #{labels.one? ? 'this variant' : 'these variants'} yourself."
      end
    end

    # What the two options became, for the note.
    def pair_lines(pair, found)
      tiers = pair.values_of(pair.tier).map { |text| "\"#{text}\" → #{pair.tier_of(text)}" }
      ones = pair.values_of(pair.which).map { |text| "\"#{text}\" → #{pair.set?(text) ? 'the set' : (pairing.letters[text] || 'nothing')}" }
      given = found.values.compact.uniq
      return [ "#{pair.tier}: #{tiers.join(', ')}; #{pair.which}: no letter given, the editions the variants hold disagree" ] if pairing.fault

      [ "#{pair.tier}: #{tiers.join(', ')}; #{pair.which}: #{ones.join(', ')}, lettered #{pairing.lettered}; " \
        "put together#{given.any? ? " as #{given.join(', ')}" : ''}" ]
    end

    def read(texts, reader)
      texts.each_with_index.map do |text, position|
        reading = values.read? ? reader.call(text) : VariantReading::Value.new(edition: nil, color: nil, letter: text[VariantReading::LETTER, 1]&.upcase)
        Value.new(number: position + 1, text: text, reading: reading)
      end
    end

    # The supplier's letter as filler is a first proposal (review of #96,
    # BB; AGENTS.md: a letter once given does not move, and the edition an
    # option of versions holds stays): where a variant of the option holds
    # an edition or a colour other than the labels read, be it a letter,
    # the shop's or a person's value, the option is read as before and
    # every variant keeps what it holds. Where what it holds is what the
    # labels read, nothing would move either way, and the labels stay.
    def holds_otherwise?(option)
      holders(option).any? do |text, prepared|
        next false unless prepared

        reading = option.values.detect { |value| value.text == text }.reading
        (holds_edition?(prepared) && prepared.edition != reading.edition) || (reading.color.present? && prepared.color.present? && prepared.color != reading.color)
      end
    end

    # Read as before because its variants hold what the labels would change.
    def unlabelled?(option) = !@labels || @unlabelled.include?(option.number)

    def open?(option) = option.values.any? { |value| open_rows(option, value).any? }

    def version_option?(option)
      list = option.values
      sets = list.count { |value| set?(value) }
      VERSION_VALUES.cover?(list.size - sets) && sets <= 1 &&
        list.any? { |value| letter?(value) || (unlabelled?(option) && value.reading.letter) || !value.reading.read? } &&
        list.none? { |value| SCOPE_WORDS.intersect?(Names.slug(value.text).split("-")) } &&
        !list.all? { |value| value.reading.color }
    end

    def worded_editions(option)
      return nil unless @description&.any?

      versions = option.values.reject { |value| set?(value) }
      reader = VariantReading.new(values)
      found = versions.to_h do |value|
        letter = ListingDescription.letter_of(value.text)
        readings = letter ? @description.worded(letter).map { |rest| reader.call(rest).edition } : []
        edition = readings.uniq.one? ? readings.first : nil
        edition = nil if edition.nil? || edition.match?(LETTER) || COMBO_KEYS.include?(Shopify::References.key(edition))
        [ value.number, edition && [ edition, @description.labelled_lines(letter) ] ]
      end
      editions = found.values
      found if editions.all? && editions.map(&:first).uniq.size == editions.size
    end

    # A worded option whose other values code reads: no model is asked
    # about it.
    def worded_settles?(option) = worded.key?(option.number) && option.values.all? { |value| worded[option.number].key?(value.number) || value.reading.read? }

    def set?(value) = COMBO_KEYS.include?(Shopify::References.key(value.reading.edition)) || value.text.match?(SET)

    # A value that is a single letter, after the filler words ("A",
    # "Version B"), also where the shop has that letter as an entry.
    def letter?(value) = Shopify::References.key(value.text.gsub(VariantReading::FILLER, " ")).to_s.match?(/\A[a-z]\z/)

    # The listed variants with a value of the option.
    def holders(option)
      @listed.filter_map do |variant|
        text = @rows.dig(variant.variant_key, option.name) or next
        [ text, @prepared[variant.variant_key] ]
      end
    end

    # What a first proposal must not move: an edition, or a colour a model
    # gave the option's values or a person set for one (#101): asked again,
    # an answer without it would leave the versions as letters.
    def held?(option) = holds_editions?(option) || (held_colours(option).any? && holders(option).any? { |_text, prepared| prepared && (model_colour?(prepared) || prepared.locked?("color")) })

    def model_colour?(prepared) = prepared.color.present? && prepared.origin_of("color") == "model"

    def holds_editions?(option)
      holders(option).any? { |_text, prepared| prepared && (in_shop?(prepared) || prepared.locked?("edition") || holds_edition?(prepared)) }
    end

    # { value text => [ [ colour, its origin ], ... ] }: the colours the
    # variants hold as those of an option's values. They are the only
    # option's, whatever is left of its versions; of several options, that
    # one's whose values tell the colours apart, and nobody's where two do.
    def held_colours(option)
      @held_colours ||= {}
      @held_colours[option.number] ||= begin
        given = colours_by_value(option)
        own = options.one? || (divides?(given) && options.none? { |other| other != option && divides?(colours_by_value(other)) })
        own ? given : {}
      end
    end

    # A person's colour stands for a value only where no variant with it
    # holds another: set for one scale, it contradicts nothing.
    def colours_by_value(option)
      holders(option).group_by(&:first).transform_values do |list|
        colours = list.filter_map { |_text, prepared| [ prepared.color, prepared.origin_of("color") ] if prepared&.color.present? }
        (colours.reject { |_colour, origin| origin == "manual" }.presence || colours).uniq(&:first)
      end.reject { |_text, colours| colours.empty? }
    end

    # One colour a value, and not the same for all.
    def divides?(given) = given.values.all?(&:one?) && given.values.flatten(1).map(&:first).uniq.many?

    # The regular edition a variant got because no option gave one is no
    # edition of an option's (review of #79, F4), here as in keep.
    def holds_edition?(prepared) = prepared.edition.present? && !default_edition?(prepared)
    def default_edition?(prepared) = prepared.origin_of("edition") == "derived" && prepared.edition == ShopValues::DEFAULT_EDITION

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
    # nothing else of the listing tells. Neither once a person set it.
    def unsure_singles(doubts, entries)
      unsure = doubts.select do |doubt|
        doubt["kind"] == "certainty" && (option = options.detect { |candidate| candidate.number == doubt["option"] }) && single?(option)
      end
      return if unsure.empty?

      open = unsure.reject { |doubt| decided?(entries.fetch(doubt["option"]).first, "edition") }
      @gaps.concat(open.map { |doubt| "#{doubt['text']} Every variant has this value: a person sets the edition." })
      texts = unsure.map { |doubt| doubt["text"] }
      @doubts -= texts
    end

    def in_shop?(prepared) = prepared.respond_to?(:shop_variant) && prepared.shop_variant.present?

    # What each value of an option gives. described: the checked
    # description of its versions, where they were compared.
    def decide(option, answers, described = nil)
      entries = option.values.map do |value|
        answer = answers[[ option.number, value.number ]]
        entry = Entry.new(option: option, value: value, combines: [], unresolved: false)
        entry.edition, entry.edition_origin = value.reading.edition, ("supplier" if value.reading.edition)
        entry.color, entry.color_origin = value.reading.color, ("supplier" if value.reading.color)
        # The supplier's wording in the description (BB) stands like the
        # value's own words.
        if (worded_edition = worded.dig(option.number, value.number))
          entry.edition, entry.edition_origin = worded_edition.first, "supplier"
        end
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
      comparison = described && comparison(plain, described)
      unwritten(option, plain) if described
      pending = pending_options.include?(option)
      claims = pending ? [] : unproven(option, plain)
      kept = !pending && keep_colours(option, plain)
      used = kept || colours(option, plain)
      used = true if comparison && !apart?(plain, used) && shown_colours(option, plain, comparison)
      combinations(option, combos, used)
      plainer(plain, used)
      unletter(option, plain, used)
      keep(option, plain, all: version_options.include?(option) || (@labels && unlabelled?(option))) unless pending
      refused(option, plain, claims) if claims.any?
      decided = described && scope(option, plain, used, comparison)
      editions(option, plain, used, apart: kept || apart?(plain, used)) unless decided
      unseen(option, plain, comparison)
      entries.each { |entry| entry.unresolved = true unless entry.answered }
      entries
    end

    # The versions of a compared option as the photos have them; nil where
    # there are not two or three, or one is not described.
    def comparison(plain, described)
      versions = plain.map { |entry| described.detect { |version| version["value"] == entry.number } }
      return nil if versions.any?(&:nil?) || !VariantScope::COUNTS.cover?(plain.size)

      verdict = VariantScope.call(versions, description: @described)
      own = plain.select { |entry| entry.edition && !entry.edition.match?(LETTER) }.to_h { |entry| [ entry.number, entry.edition ] }
      difference = VariantDifference.new(
        versions, verdict: verdict, values: values, labels: plain.to_h { |entry| [ entry.number, entry.text ] }, own: own,
        colours: plain.to_h { |entry| [ entry.number, entry.color ] }
      )
      Comparison.new(versions: versions, verdict: verdict, difference: difference)
    end

    # A colour of a compared option that is not written (check 6) is not
    # used, and so none of the option's is (check 7): what the photos show
    # of the versions' colours is asked for apart (#101, check 21). A colour
    # a variant with the value holds already is no new one: it stays, with
    # its doubt.
    def unwritten(option, plain)
      return if plain.all? { |entry| entry.color.nil? || written_colour?(entry) || holds_colour?(entry) }

      no_colours(option, plain)
    end

    # The colours the photos show, where check 21 bore them out (owner,
    # 2026-12-21, #101): true where they are used.
    def shown_colours(option, plain, comparison)
      given = comparison.difference.finding.colours or return false

      plain.each { |entry| entry.color, entry.color_origin = given.fetch(entry.number), "model" }
      @unused.delete(option.number)
      @shown_colours << option.number
      @shown[option.number] = "the photos show the same contents in different colours (#{photos(comparison)})"
      true
    end

    # Whether the colours tell the values of an option apart.
    def apart?(plain, used) = used && plain.map(&:color).uniq.size == plain.size

    # Where the colours tell the versions of an option apart, a bare letter
    # code read is no edition (owner, 2026-12-21, #96, BD): "A" / "B" with
    # the colours red and blue are the regular edition in two colours, as
    # "A: Red apple" / "B: Blue apple" are. Only for an option not held (a
    # letter a variant holds stays), and only where every colour is written
    # (check 6) or borne out by the photos (check 21; owner, 2026-12-21,
    # #101).
    def unletter(option, plain, used)
      return unless pending_options.include?(option) && apart?(plain, used)
      return unless @shown_colours.include?(option.number) || plain.all? { |entry| written_colour?(entry) }

      plain.each { |entry| entry.edition = entry.edition_origin = nil if bare_letter?(entry) }
    end

    # The edition code read from a value that is nothing but a letter.
    def bare_letter?(entry) = entry.edition_origin == "supplier" && entry.edition.to_s.match?(LETTER) && letter?(entry.value)

    def holds_colour?(entry) = holders(entry.option).any? { |text, prepared| text == entry.text && prepared&.color == entry.color }

    # An edition that says more than a letter.
    def names_more?(entry) = entry.edition.present? && !bare_letter?(entry)

    # Check 6 found the colour written in the listing.
    def written_colour?(entry) = entry.color_origin == "supplier" || !@unwritten.include?([ entry.option.number, entry.number ])

    # A colour is used only where every value of the option that is no
    # combination has one and, where there are several, they are not all
    # the same (check 7). Otherwise the option gives no colour.
    def colours(option, plain)
      given = plain.map(&:color)
      used = plain.any? && given.all?(&:present?) && (plain.size == 1 || given.uniq.size > 1)
      no_colours(option, plain) unless used
      used
    end

    def no_colours(option, plain)
      dropped = plain.select(&:color)
      @unused[option.number] = dropped.map { |entry| "#{entry.color} (\"#{entry.text}\")" } if dropped.any?
      dropped.each { |entry| entry.color = entry.color_origin = nil }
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

    # The editions a variant of an option of versions holds stay, like a
    # letter (owner, 2026-12-15): a later run reads the words again, but
    # does not move them. Letters are kept by kept_letters, a person's
    # values and those of the shop's variants by final; the regular edition
    # a variant got because the option gave none is no edition of the
    # option's. A value no variant holds an edition for is proposed alone.
    # all: false for an option of another kind: what this run reads stands,
    # and what is held stays only where the run would give a letter or
    # nothing (#101).
    def keep(option, plain, all: true)
      held = holders(option).each_with_object({}) do |(text, prepared), result|
        next unless prepared && prepared.edition.present? && !prepared.edition.to_s.match?(LETTER)

        origin = prepared.origin_of("edition")
        next if origin.nil? || origin == "manual" || default_edition?(prepared)

        result[text] ||= [ prepared.edition, origin ]
      end
      plain.each do |entry|
        next unless held.key?(entry.text) && (all || !names_more?(entry))

        hold(entry, "edition", *held[entry.text])
      end
    end

    # The colours the values of an option hold stay (#101): a run that does
    # not say them again drops none for a letter. Only colours it gives
    # every value, all different and written in the listing, take their
    # place. No bare letter comes back beside them, and a letter held stays.
    # A new value the colours leave without one of its own waits for a
    # person, unless they settled it. Where the variants with one value hold
    # different colours, each keeps its own, in doubt. A person's colour is
    # held no more than their edition is (#keep): it is locked on its variant,
    # and one they unlocked, or one added with the same value, gets what this
    # run gives it, or waits. true where colours are held.
    def keep_colours(option, plain)
      held = held_colours(option).slice(*plain.map(&:text))
      return false if held.empty?

      given = plain.all? { |entry| entry.color.present? && written_colour?(entry) } && apart?(plain, true)
      torn = given ? [] : plain.select { |entry| held.fetch(entry.text, []).many? }
      torn.each { |entry| tear(entry, held[entry.text]) }
      (plain - torn).each do |entry|
        colour, origin = held.fetch(entry.text, []).first
        hold(entry, "color", colour, origin) if colour && origin != "manual" && (!given || entry.color == colour)
      end
      regular(option, plain) unless holders(option).any? { |_text, prepared| prepared&.edition.to_s.match?(LETTER) }

      added = plain.reject { |entry| held.key?(entry.text) || decided?(entry, "edition", "color") }
      added.select! { |entry| entry.color.nil? || plain.any? { |other| !other.equal?(entry) && other.color == entry.color } }
      waits_beside_colours(option, plain, added) if added.any?
      true
    end

    # Different colours for one value: no colour is the value's, each variant
    # keeps its own (#assign), and a person confirms or corrects them. Read
    # from what the variants hold in every run, so no variant is marked.
    def tear(entry, colours)
      entry.color = entry.color_origin = nil
      return if decided?(entry, "color")

      @unconfirmed << "The variants with \"#{entry.text}\" (#{entry.option.name}) hold different colours: #{colours.map(&:first).join(' and ')}."
    end

    # The value a variant holds, with its origin: confirmed where this run
    # says the same, else kept.
    def hold(entry, field, value, origin)
      entry.holds = entry.holds.to_h.merge(field => entry.public_send(field) == value ? :confirmed : :kept)
      entry.public_send(:"#{field}=", value)
      entry.public_send(:"#{field}_origin=", origin || "model")
    end

    # Versions told apart by their colours: the regular edition a variant
    # holds stays where the words name none, and a bare letter is none.
    def regular(option, plain)
      plain.each do |entry|
        next if names_more?(entry)

        default = holders(option).any? { |text, prepared| text == entry.text && prepared && default_edition?(prepared) }
        entry.edition = default ? values.name("edition", ShopValues::DEFAULT_EDITION) : nil
        entry.edition_origin = entry.edition && "derived"
      end
    end

    # Only what is new waits: the letters given before stay as well.
    def waits_beside_colours(option, plain, added)
      restore_letters(option, plain - added)
      wait(option, added, "the other versions are told apart by their colours, and #{quoted(added)} #{added.one? ? 'has' : 'have'} none of #{added.one? ? 'its' : 'their'} own: " \
                          "a person sets the edition and the colour")
    end

    # The letters the values hold, where the rest of the option waits.
    def restore_letters(option, plain)
      kept_letters(option, plain).each do |number, held|
        entry = plain.detect { |candidate| candidate.number == number }
        letter(entry, held, bare_letter?(entry) ? "supplier" : "derived")
      end
    end

    # Whether a person settled the value: each variant with it is the
    # shop's, left out, or has one of the fields from them. Nothing is asked
    # of them about it any more.
    def decided?(entry, *fields) = rows_of(entry).then { |rows| rows.any? && rows.all? { |row| in_shop?(row) || row.excluded? || fields.any? { |field| row.locked?(field) } } }

    # Whether a person set the edition of the value, for each variant with it.
    def set_by_person?(entry) = rows_of(entry).then { |rows| rows.any? && rows.all? { |row| row.locked?("edition") } }

    def rows_of(entry) = holders(entry.option).filter_map { |text, prepared| prepared if text == entry.text }

    # What the photos say of the versions of a compared option (owner,
    # 2026-12-15, #79; Imports::VariantScope). true where it decided the
    # editions, or that they wait for a person; false where they follow the
    # words as before. Not used where the colours tell the values apart:
    # then the colours stand. Regular, Deluxe or Exclusive a model reads in
    # the words is a claim about the scope, not the supplier's word (review
    # of #79, F1): it stands only where the photos show versions of
    # increasing scope in the same order; otherwise the option waits. For
    # versions of the same scope the photos may name entries of the shop
    # (owner, 2026-12-21, #101; VariantDifference).
    def scope(option, plain, used, comparison)
      claims = plain.select { |entry| entry.edition_origin == "model" && SCOPE_KEYS.include?(Shopify::References.key(entry.edition)) }
      return unverified(option, plain, claims, "the photos were not compared for them") unless comparison
      return false if claims.empty? && apart?(plain, used)

      versions, verdict = comparison.versions, comparison.verdict
      @scoped[option.number] = { verdict: verdict, versions: versions.zip(plain) }
      letters = plain.map { |entry| letter?(entry.value) }
      if verdict.tiers?
        tiers(option, plain, comparison, claims)
      elsif claims.any?
        unverified(option, plain, claims, verdict.level? ? "#{sources} show versions of the same scope" : "#{not_told} the versions apart (#{verdict.reason})")
      elsif verdict.level?
        # Versions of the same scope follow the words where neither the LED
        # pair nor the photos' entries decide; the note then says only what
        # the photos named and was not used.
        led(option, plain, versions, letters) || named(option, plain, comparison) || lone_letter(option, plain) || not_used(option, comparison)
      elsif letters.none? || plain.none? { |entry| names_more?(entry) }
        # Letters hold without a person (owner, 2026-12-21, #101); a letter
        # beside a named version waits.
        not_used(option, comparison)
        @shown[option.number] = "#{not_told(past: true)} the versions apart (#{verdict.reason}), so they follow the words"
        false
      else
        wait(option, plain, "#{not_told} what the versions #{quoted(plain)} contain or which is which (#{verdict.reason}): a person sets the editions")
      end
    end

    # The sources a sentence names: the photos, and the description where
    # the question carried it.
    def sources = @described ? "the photos and the description" : "the photos"

    # "the photos do not tell", or with the description "neither the
    # photos nor the description tell".
    def not_told(past: false)
      if @described
        "neither the photos nor the description #{past ? 'told' : 'tell'}"
      else
        past ? "the photos did not tell" : "the photos do not tell"
      end
    end

    # The shop's entries the photos name for the versions the words do not,
    # where checks 18 to 20 pass (owner, 2026-12-21, #101): a bare letter
    # gives way to them. false where they do not.
    def named(option, plain, comparison)
      given = comparison.difference.finding.editions or return false

      plain.each { |entry| entry.edition, entry.edition_origin = given[entry.number], "model" if given.key?(entry.number) }
      @scoped.delete(option.number)
      @shown[option.number] = "the photos show the same contents (#{photos(comparison)})"
      true
    end

    # A bare letter beside a version the words name more than a letter, and
    # neither the lighting nor the photos named it: a person's case (owner,
    # 2026-12-14), not one of simple letters. false where there is none.
    def lone_letter(option, plain)
      bare, more = plain.select { |entry| bare_letter?(entry) }, plain.select { |entry| names_more?(entry) }
      return false if bare.empty? || more.empty?

      wait(option, plain, "#{sources} show versions of the same scope, #{quoted(more)} #{more.one? ? 'names an edition' : 'name editions'} of the shop, " \
                          "and #{quoted(bare)} #{bare.one? ? 'is a letter' : 'are letters'} only: a person sets the editions")
    end

    # What the photos named and code does not use goes into the note; the
    # versions follow the words: false.
    def not_used(option, comparison)
      @scoped.delete(option.number)
      @not_used[option.number] = comparison.difference.finding.unused
      false
    end

    # The photos a proposal rests on, version by version: "photos 1, 4 / 2, 5".
    def photos(comparison) = "photos #{comparison.versions.map { |version| version['photos'].join(', ') }.join(' / ')}"

    # Regular, Deluxe and, for a third, Exclusive in the order of the
    # chain, each the shop's entry; all of them or none. What a model read
    # in the words must be what the chain gives. An entry the photos name
    # for a version gives way, like a feature the words name.
    def tiers(option, plain, comparison, claims)
      verdict = comparison.verdict
      by_value = plain.index_by { |entry| entry.value.number }
      names = ShopValues::SCOPE_EDITIONS_BY_COUNT.fetch(plain.size)
      given = verdict.order.zip(names).to_h
      against = claims.reject { |entry| Shopify::References.key(entry.edition) == Shopify::References.key(given.fetch(entry.value.number)) }
      return unverified(option, plain, against, "#{sources} show the versions of increasing scope in another order") if against.any?

      found = names.map { |name| values.name("edition", name) }
      if found.any?(&:nil?)
        missing = names.zip(found).select { |_name, entry| entry.nil? }.map(&:first)
        return wait(option, plain, "#{sources} show #{plain.size} versions of increasing scope, and the shop has no edition #{missing.map { |name| "\"#{name}\"" }.join(' or ')}: create it in Shopify and read the shop's entries again, or set the variants")
      end

      worded = plain.filter_map { |entry| entry.edition if entry.edition && !entry.edition.match?(LETTER) }
      @scoped[option.number][:replaced] = (worded + comparison.versions.filter_map { |version| comparison.difference.name(version) }).uniq
      verdict.order.zip(found).each do |number, edition|
        entry = by_value.fetch(number)
        entry.edition, entry.edition_origin = edition, "model"
      end
      true
    end

    # Level versions: as the words have them, except a letter beside a
    # value that reads as With LED or No LED, which gets the counterpart
    # (the issue's example, "A" / "B (with LED)" of the same scope), where
    # the lighting the photos show does not say otherwise.
    def led(option, plain, versions, letters)
      return false unless plain.size == 2 && letters.one?

      letter, worded = letters.first ? plain : plain.reverse
      lighting = versions.zip(plain).to_h { |version, entry| [ entry, version["lighting"] ] }
      wanted = ShopValues::LIGHTING.find { |name, _other| Shopify::References.key(name) == Shopify::References.key(worded.edition) }&.last
      return false unless wanted

      lit = Shopify::References.key(wanted) == Shopify::References.key(ShopValues::WITH_LED)
      return false if lighting[letter] == (lit ? "no" : "yes") || lighting[worded] == (lit ? "yes" : "no")

      found = values.name("edition", wanted)
      return wait(option, plain, "the photos show the same versions but for the lighting, and the shop has no edition \"#{wanted}\": create it in Shopify and read the shop's entries again, or set the variants") unless found

      letter.edition, letter.edition_origin = found, "model"
      true
    end

    # A model's Regular, Deluxe or Exclusive the photos do not bear out:
    # the option waits. false where there is none, so that the words stand.
    def unverified(option, plain, claims, why)
      return false if claims.empty?

      read = claims.map { |entry| "\"#{entry.text}\" as #{entry.edition}" }.join(" and ")
      wait(option, plain, "the model reads #{read}, and #{why}: a person sets the editions")
    end

    # A model's Regular, Deluxe or Exclusive for a version of an option that
    # is not compared (any more) is a claim no photo bore out: it is not used,
    # and the value keeps what it holds. The claimed values, except those
    # that hold just that edition.
    def unproven(option, plain)
      return [] unless version_options.include?(option)

      claims = plain.select do |entry|
        entry.edition_origin == "model" && SCOPE_KEYS.include?(Shopify::References.key(entry.edition)) &&
          rows_of(entry).none? { |row| holds_edition?(row) && row.edition == entry.edition }
      end
      claims.map { |entry| [ entry, entry.edition ] }.each { |entry, _edition| entry.edition = entry.edition_origin = nil }
    end

    # A claimed value that holds no edition waits until a person sets it:
    # what they set for another version proves nothing (#101).
    def refused(option, plain, claims)
      open = claims.select { |entry, _edition| entry.edition.nil? && rows_of(entry).none? { |row| row.edition.present? && row.origin_of("edition") != "manual" } && !decided?(entry, "edition") }
      return if open.empty?

      restore_letters(option, plain - open.map(&:first))
      read = open.map { |entry, edition| "\"#{entry.text}\" as #{edition}" }.join(" and ")
      wait(option, open.map(&:first), "the model reads #{read}, and no photo bears it out: a person sets the edition")
    end

    # The option waits for a person: no edition is given to any of its
    # values.
    def wait(option, plain, sentence)
      @gaps << "#{option.name}: #{sentence}."
      plain.each do |entry|
        entry.edition = entry.edition_origin = nil
        entry.answered = false
      end
      true
    end

    # Letters rest on photos that were looked at (#101): where the versions
    # of a pending option were not told apart, or not compared at all, and a
    # photo of the listing waits for a person's decision, the option waits
    # instead of being lettered.
    def unseen(option, plain, comparison)
      return unless @unseen && pending_options.include?(option) && !comparison&.verdict&.told?
      return if plain.none? { |entry| entry.edition.to_s.match?(LETTER) }

      [ @lettered, @shown ].each { |notes| notes.delete(option.number) }
      wait(option, plain, "a photo of the listing waits for a person's decision, so the versions #{quoted(plain)} were not compared in all photos: approve the photo or leave it out, or set the editions")
    end

    def withhold(entries)
      entries.each do |entry|
        entry.edition = entry.edition_origin = nil
        entry.answered = false
        entry.unresolved = true
      end
    end

    def quoted(entries) = entries.map { |entry| "\"#{entry.text}\"" }.join(" and ")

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
    # there is one value, else letters by code; bare letters beside values
    # nothing names, letters for all of them (#101), unless one of these is
    # worded as a set or names a colour of the shop; some named and some
    # not, the one edition named where the colours tell the values apart
    # (owner, 2026-12-14: "Regular" beside "Pink"), else a person's case,
    # until they set the edition. A bare letter beside editions written out
    # is one as well. apart: the colours tell the values apart, or are held
    # as what does.
    def editions(option, plain, used, apart:)
      return if plain.empty? || plain.any? { |entry| !entry.answered }

      kept = kept_letters(option, plain)
      plain -= bare_beside_named(option, plain, kept)
      named, unnamed = plain.partition(&:edition)
      if unnamed.empty?
        nil
      elsif named.any? && named.all? { |entry| bare_letter?(entry) } && unnamed.none? { |entry| set?(entry.value) || names_colour?(entry) }
        letters(option, plain, kept)
      elsif named.empty?
        letters(option, plain, kept) if !(apart || plain.one?) || kept.any?
      elsif used && named.map(&:edition).uniq.one?
        unnamed.each { |entry| entry.edition, entry.edition_origin = named.first.edition, "derived" }
      elsif (unnamed = unnamed.reject { |entry| decided?(entry, "edition") }).any?
        @gaps << "#{option.name}: #{named.map { |entry| "\"#{entry.text}\"" }.join(', ')} #{named.one? ? 'names an edition' : 'name editions'} of the shop, " \
                 "#{unnamed.map { |entry| "\"#{entry.text}\"" }.join(', ')} #{unnamed.one? ? 'does' : 'do'} not: a person sets the editions."
        unnamed.each { |entry| entry.answered = false }
      end
    end

    # "C" beside "Regular" and "Deluxe": it says nothing about the version
    # (#101). A letter a variant holds stays. The values that wait.
    def bare_beside_named(option, plain, kept)
      more = plain.select { |entry| entry.edition && !entry.edition.match?(LETTER) }
      bare = plain.select { |entry| bare_letter?(entry) && !kept.key?(entry.number) && !decided?(entry, "edition") }
      return [] if more.empty? || bare.empty?

      wait(option, bare, "#{quoted(more)} #{more.one? ? 'has an edition' : 'have editions'} written out, and #{quoted(bare)} #{bare.one? ? 'is a letter' : 'are letters'} only: a person sets the edition")
      bare
    end

    # The supplier's words name a colour of the shop for the value: in the
    # value itself ("Black ver.", "B: Red dress"), or in a line of the
    # description labelled with its letter.
    def names_colour?(entry)
      list = values.names("color")
      said = colour_words(entry.text)
      list.any? do |colour|
        wanted = colour_words(colour)
        (wanted.any? && said.each_cons(wanted.size).any?(wanted)) || @description&.states_colour?(entry.text, colour, list)
      end
    end

    def colour_words(text) = Names.slug(text).split("-").map { |word| word == "grey" ? "gray" : word }

    # The letters a value may state, for the letters that must not cross
    # them: in every form the lines of the letters read ("B with LED", "Type
    # B", "(B) Yoo", "Yoo (B)", "B_Yoo"), and a capital that stands alone
    # anywhere in it ("Type-B", "Yoo (Ver. B)"). One list for both
    # (Imports::VersionLines.letters_in), so that a letter and its line
    # never disagree. The initial of a name is none where the listing's
    # title has the name with it ("Monkey D. Luffy").
    def stated_letters(text)
      text = VersionLines.without_initials(text) { |name| in_title?(name) }
      (VersionLines.letters_in(text) + VersionLines.letters_in(text.gsub(VariantReading::FILLER, " "))).uniq
    end

    # The words stand in the listing's title, whole and side by side.
    def in_title?(text)
      wanted = VariantPair.words(text)
      wanted.any? && VariantPair.words(@title).each_cons(wanted.size).any?(wanted)
    end

    # Letters by code (check 9, 10): the supplier's own where every value
    # has one and they differ; else A, B, C in the supplier's order, a
    # letter once given kept while its variant is listed, a new value taking
    # the next letter no variant of the product holds. A letter the order
    # would give a value that states another ("B (with LED)" before "A: Foo")
    # is not given: a person's case (#101). A value whose edition a person
    # set takes none.
    def letters(option, plain, kept)
      plain = plain.reject { |entry| !kept.key?(entry.number) && set_by_person?(entry) }
      return if plain.empty?

      own = plain.map(&:letter)
      if kept.empty? && own.all?(&:present?) && own.uniq.size == own.size
        plain.each { |entry| letter(entry, entry.letter, "supplier") }
        @lettered[option.number] = "as the supplier wrote them"
        return
      end

      held = @all_prepared.filter_map { |variant| variant.edition if variant.edition.to_s.match?(LETTER) } - kept.values
      free = ShopValues::LETTERS - held - kept.values
      given = plain.to_h { |entry| [ entry.number, kept[entry.number] || free.shift ] }
      settled, new = plain.partition { |entry| kept.key?(entry.number) }
      crossed = new.select { |entry| given[entry.number] && (stated_letters(entry.text) - [ given[entry.number] ]).any? }
      if crossed.any?
        # The letters given before stay; what has none waits.
        wait(option, new, "in the supplier's order #{crossed.map { |entry| "\"#{entry.text}\" would be lettered #{given[entry.number]}" }.join(' and ')}, " \
                          "against the letter the supplier wrote: a person sets the editions")
      else
        settled = plain
        @lettered[option.number] = "in the supplier's order"
      end
      settled.each { |entry| letter(entry, given[entry.number], bare_letter?(entry) ? "supplier" : "derived") }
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
    # derived, or the supplier's where the value is nothing but that
    # letter). Like the release date and the surcharge, it is kept.
    def kept_letters(option, plain)
      plain.each_with_object({}) do |entry, kept|
        @listed.each do |variant|
          next unless @rows.dig(variant.variant_key, option.name) == entry.text

          prepared = @prepared[variant.variant_key]
          next unless prepared && prepared.edition.to_s.match?(LETTER)
          next unless prepared.origin_of("edition") == "derived" || (bare_letter?(entry) && prepared.edition == entry.edition)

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
        colours = given.select(&:color)
        prepared = @prepared[variant.variant_key]
        # A model's colour the variant holds stays also where it is no
        # single option's, and the regular edition beside it: a bare letter
        # does not take its place.
        own = prepared.color if colours.empty? && prepared && model_colour?(prepared)
        editions = given.select { |entry| entry.edition && !(own && default_edition?(prepared) && bare_letter?(entry)) }
        label = variant.name.presence || variant.variant_key
        if editions.size > 1 && !own_value?(prepared, "edition")
          @gaps << "Variant \"#{label}\": #{editions.map { |entry| entry.option.name }.join(' and ')} each give an edition; a variant has one."
          @crowded = true
        end
        if colours.size > 1 && !own_value?(prepared, "color")
          @gaps << "Variant \"#{label}\": #{colours.map { |entry| entry.option.name }.join(' and ')} each give a colour; a variant has one."
        end
        edition = editions.one? ? editions.first : nil
        colour = colours.one? ? colours.first : nil
        default = default_edition(label) if editions.empty? && unresolved.empty?
        unconfirmed(label, prepared, "edition", "edition", edition.edition) if edition&.holds.to_h["edition"] == :kept && edition.edition_origin == "model"
        unconfirmed(label, prepared, "color", "colour", own || colour.color) if own || (colour&.holds.to_h["color"] == :kept && colour.color_origin == "model")
        result[variant.variant_key] = Assignment.new(
          edition: edition&.edition || default, edition_origin: edition ? edition.edition_origin : ("derived" if default),
          color: colour&.color || own, color_origin: colour ? colour.color_origin : ("model" if own), unresolved: unresolved
        )
      end
    end

    # What the options give a variant is not asked for where its value is
    # not theirs to give (#116): a person set it, the variant is the shop's
    # (#final), or it is left out for its price and nothing is asked about
    # it until it returns. Two options that each give one are no gap then.
    def own_value?(prepared, field) = prepared.present? && (in_shop?(prepared) || prepared.excluded? || (prepared.locked?(field) && (field != "edition" || prepared.edition.present?)))

    # More values than one question takes are a person's to set, and they
    # did: every variant with such a value has its edition from them (#116).
    def asked_of_nobody? = asked_options.all? { |option| holders(option).all? { |_text, prepared| own_value?(prepared, "edition") } }

    # While a doubt about what the variants hold is open, a value this run
    # did not say again stays in doubt (#101): it is not settled by silence.
    # Of a variant that is left out it waits, unsaid, for its return.
    def unconfirmed(label, prepared, field, word, value)
      return if prepared.nil? || !doubted?(prepared) || prepared.locked?(field) || in_shop?(prepared)
      return @unseen_doubts |= [ prepared.variant_key ] if prepared.excluded?

      @unconfirmed << "The #{word} #{value} of \"#{label}\" was in doubt, and this run did not confirm it."
      @doubted_keys[@unconfirmed.last] << prepared.variant_key
    end

    def doubted?(prepared) = @doubted == true || @doubted.include?(prepared.variant_key)

    # A doubt is open about a variant with the value.
    def doubted_value?(entry) = holders(entry.option).any? { |text, prepared| text == entry.text && prepared && doubted?(prepared) }

    # The variants in doubt the supplier no longer lists: nothing is asked of
    # a person until they return.
    def withdrawn_in_doubt
      listed = @listed.map(&:variant_key)
      @all_prepared.select { |prepared| doubted?(prepared) && !listed.include?(prepared.variant_key) }.map(&:variant_key)
    end

    # "Regular", as the shop has it where the listing reads the shop's
    # lists; as it always was where it does not.
    def default_edition(label)
      return ShopValues::DEFAULT_EDITION unless to_read? && values.read?

      values.name("edition", ShopValues::DEFAULT_EDITION).tap do |name|
        @gaps << "Variant \"#{label}\": the shop has no edition \"#{ShopValues::DEFAULT_EDITION}\"." unless name
      end
    end

    # A person set the edition of every variant that is offered, or the shop
    # has it, and nothing is missing among them: whatever the options, the
    # model or its answer left open is no reason to wait any more (#116). A
    # doubt is no gap and stays. An edition a person left empty settles
    # nothing.
    def set_by_people?(assignments)
      offered = @listed.map { |variant| @prepared[variant.variant_key] }.reject { |prepared| prepared&.excluded? }
      return false unless offered.any? && offered.all? { |prepared| prepared && prepared.edition.present? && (in_shop?(prepared) || prepared.locked?("edition")) }

      VariantCompleteness.gaps(outcome(assignments)).empty?
    end

    # Complete and distinct (check 12; Imports::VariantCompleteness), over
    # the listed variants that are not excluded, with a person's values and
    # those of a variant the shop has as they are.
    def complete(assignments) = @gaps.concat(VariantCompleteness.gaps(outcome(assignments)))

    # [ [ the variant's name, what it ends up with ] ]
    def outcome(assignments)
      @listed.filter_map do |variant|
        prepared = @prepared[variant.variant_key]
        next if prepared&.excluded?

        proposed = assignments.fetch(variant.variant_key)
        values = {
          "edition" => final(prepared, "edition", proposed.edition), "color" => final(prepared, "color", proposed.color), "scale" => prepared&.scale.presence
        }
        [ variant.name.presence || variant.variant_key, values ]
      end
    end

    # What a variant ends up with: a person's value, the value a variant of
    # the shop has, or the proposal.
    def final(prepared, field, proposed)
      return proposed unless prepared
      return prepared.public_send(field).presence if prepared.locked?(field) || in_shop?(prepared)

      proposed
    end

    # A colour doubt counts only where the colour is used, and not where the
    # photos bore the colour out (check 21). That the model was not sure of a
    # value counts only where the value took something from it: a letter of
    # code's, or the supplier's own word, is no less sure for it (owner,
    # 2026-12-21, #101), and nor is what a variant held before without a
    # doubt.
    def relevant_doubts(answer, entries)
      answer.doubts.select do |doubt|
        entry = entries.fetch(doubt["option"], []).detect { |candidate| candidate.number == doubt["value"] }
        next !settled_by_code?(entry, answer) unless doubt["kind"] == "colour"

        entry&.color.present? && entry.taken?("color", doubted_value?(entry)) && !@shown_colours.include?(doubt["option"])
      end.each { |doubt| @doubted_keys[doubt["text"]].concat(keys_of(doubt)) }.map { |doubt| doubt["text"] }.uniq
    end

    # The keys of the listed variants with the value a doubt is about.
    def keys_of(doubt)
      option = options.detect { |candidate| candidate.number == doubt["option"] }
      text = option&.values&.detect { |value| value.number == doubt["value"] }&.text
      text ? @listed.map(&:variant_key).select { |key| @rows.dig(key, option.name) == text } : []
    end

    # The value took no edition, no colour and no set from the model, and
    # the model did answer how sure it was.
    def settled_by_code?(entry, answer)
      return false unless entry && Ai::Prompts::VariantOptions::CERTAINTY.include?(answer.values.dig([ entry.option.number, entry.number ], "certainty"))

      !entry.combination? && %w[edition color].none? { |field| entry.taken?(field, doubted_value?(entry)) }
    end

    # What each asked value became, for the note and the doubt.
    def lines(entries, list = asked_options)
      list.map do |option|
        parts = entries.fetch(option.number).map do |entry|
          became = [ ("edition #{entry.edition}" if entry.edition), ("colour #{entry.color}" if entry.color) ].compact
          "\"#{entry.text}\" → #{became.any? ? became.join(', ') : 'nothing'}"
        end
        extra = []
        extra.concat(scope_lines(option)) if @scoped.key?(option.number)
        extra << @shown[option.number] if @shown.key?(option.number)
        extra.concat(@not_used.fetch(option.number, []))
        extra << "no edition of the shop fits, lettered #{@lettered[option.number]}" if @lettered.key?(option.number)
        extra << "as the description words them (#{worded_lines(option)})" if worded.key?(option.number)
        extra << "the colours were not used: #{@unused[option.number].join(', ')}" if @unused.key?(option.number)
        "#{option.name}: #{parts.join(', ')}#{"; #{extra.join('; ')}" if extra.any?}"
      end
    end

    def worded_lines(option)
      numbers = worded.fetch(option.number).values.flat_map(&:last).uniq.sort
      "#{numbers.one? ? 'line' : 'lines'} #{numbers.join(', ')}"
    end

    # What the photos showed of each version, where they decided or were
    # set aside.
    def scope_lines(option)
      scoped = @scoped.fetch(option.number)
      verdict = scoped[:verdict]
      return [] unless verdict.told?

      shown = scoped[:versions].map { |version, entry| "\"#{entry.text}\" #{contents(version)}#{cited(version)}" }
      described = scoped[:versions].any? { |version, _entry| Array(version["lines"]).any? }
      lines = [ "#{described ? 'the photos and the description show' : 'the photos show'} #{shown.join(', ')}" ]
      lines << (verdict.tiers? ? "versions of increasing scope" : "versions of the same scope")
      lines << "#{scoped[:replaced].join(', ')} #{scoped[:replaced].one? ? 'was' : 'were'} not used" if scoped[:replaced]&.any?
      lines
    end

    # The lines of the description a version rests on, by number only:
    # the supplier's text is never part of a note.
    def cited(version)
      numbers = Array(version["lines"])
      return "" if numbers.empty?

      " (#{numbers.one? ? 'line' : 'lines'} #{numbers.join(', ')} of the description)"
    end

    def contents(version)
      parts = [ { "none" => "no base", "plain" => "a plain base", "scenic" => "a scenic base" }.fetch(version["base"]) ]
      parts << "a backdrop" if version["backdrop"] == "yes"
      parts << "further figures" if version["extra_figures"] == "yes"
      parts << "extra parts" if version["extra_parts"] == "yes"
      parts << "lighting" if version["lighting"] == "yes"
      "with #{parts.to_sentence}"
    end
  end
end
