module Imports
  # What the photos may name for the versions of an option that are of the
  # same scope (owner, 2026-12-21, #101; docs/IMPORT.md, "Variants", checks
  # 18 to 21): the entry of the shop's editions that sets each apart, or the
  # shop's colour of each where they differ in a colour and in nothing else.
  # The model proposes both beside its description of each version
  # (Ai::Tasks::ReadVariantOptions); here code says whether a proposal is
  # used: for all versions or for none. Regular, Deluxe and Exclusive are
  # never taken from a name: they follow from the scope (VariantScope).
  # Pure: it reads what it is given and the shop's entries.
  #
  #   VariantDifference.call(versions, verdict: verdict, values: values, labels: { 1 => "A", 2 => "B" })
  #   # => Finding(editions: { 1 => "Naughty", 2 => "Bikini" }, colours: nil, unused: [])
  class VariantDifference
    YES = "yes".freeze
    # The one edition each lighting allows.
    LIGHTING = { ShopValues::WITH_LED => "yes", ShopValues::NO_LED => "no" }.freeze

    # editions: { value number => entry } for the versions the words do not
    # name, or nil; colours: { value number => entry } for every version, or
    # nil. At most one of the two. unused: what the photos named and code
    # does not use, sentences for the note.
    Finding = Data.define(:editions, :colours, :unused)

    def self.call(versions, **options) = new(versions, **options).finding

    # versions: as VariantScope takes them, with "colour_only", "colour" and
    # "edition". verdict: VariantScope's. own: { value number => edition }
    # the option's words gave, letters aside. colours: { value number =>
    # colour } the words were read with. labels: { value number => the
    # value's text }, for the sentences.
    def initialize(versions, verdict:, values:, labels:, own: {}, colours: {})
      @versions = versions
      @verdict = verdict
      @values = values
      @labels = labels
      @own = own
      @colours = colours
    end

    def finding
      @finding ||= begin
        editions = named_editions unless edition_fault
        colours = shown_colours unless colour_fault
        Finding.new(editions: editions, colours: colours, unused: [ *(unused_editions unless editions), *(unused_colours unless colours) ])
      end
    end

    # The shop's entry a version's name from the photos is, or nil (check
    # 18): never a name of a version's scope, a letter, a lettered entry
    # ("Regular A"), or one that joins others ("A+B", "Combo").
    def name(version)
      found = version["edition"] && @values.name("edition", version["edition"])
      found unless found.nil? || barred?(found)
    end

    private

    def number(version) = version["value"]
    def names = @names ||= @versions.to_h { |version| [ number(version), name(version) ] }
    def unnamed = @unnamed ||= @versions.map { |version| number(version) } - @own.keys
    def named_editions = names.slice(*unnamed)

    def barred?(entry)
      key = Shopify::References.key(entry)
      VariantProposal::SCOPE_KEYS.include?(key) || VariantProposal::COMBO_KEYS.include?(key) ||
        [ VariantProposal::LETTER, VariantProposal::LETTERED, VariantProposal::SET ].any? { |pattern| entry.match?(pattern) }
    end

    # Check 19: versions of the same scope, each in a photo and known there,
    # and the model sure of each (VariantScope says so by its verdict).
    def scope_fault
      return "the photos did not tell the versions apart" unless @verdict.told?
      return "the photos do not show versions of the same scope" unless @verdict.level?

      "a version is in no photo, or not known there" unless @verdict.shown
    end

    # Check 20: why the photos' entries are not used, or nil where every
    # version ends with an edition of its own: the words' where they gave
    # one, else the photos' name; all different, none against the lighting.
    def edition_fault
      @edition_fault ||= if unnamed.empty? then "the option's words name every version"
      elsif scope_fault then scope_fault
      elsif names.values_at(*unnamed).any?(&:nil?) then "not every version has an entry of the shop that may name it"
      elsif editions.values.map { |entry| Shopify::References.key(entry) }.uniq.size < editions.size then "two versions would have the same"
      elsif @versions.any? { |version| against_lighting?(version) } then "the lighting the photos show says otherwise"
      elsif @versions.any? { |version| version["colour_only"] == YES } then "the model also says that the versions differ in colour only"
      end
    end

    def editions = names.merge(@own)

    def against_lighting?(version)
      wanted = LIGHTING.find { |name, _lit| Shopify::References.key(name) == Shopify::References.key(editions[number(version)]) }&.last
      wanted && version["lighting"] != wanted
    end

    # Check 21: why the photos' colours are not used, or nil.
    def colour_fault
      @colour_fault ||= if scope_fault then scope_fault
      elsif @versions.any? { |version| version["colour_only"] != YES } || lightings.size > 1 then "the photos do not show that the versions differ in colour only"
      elsif shown_colours.values.any?(&:nil?) then "not every version has a colour of the shop"
      elsif shown_colours.values.map { |colour| colour_key(colour) }.uniq.size < @versions.size then "two versions would have the same"
      elsif names.values.any? then "the model also names editions"
      elsif @own.any? then "the option's words name an edition"
      elsif @colours.any? { |value, colour| colour && colour_key(colour) != colour_key(shown_colours[value]) } then "the option's words were read with another colour"
      end
    end

    def lightings = @versions.map { |version| version["lighting"] }.uniq

    def shown_colours
      @shown_colours ||= @versions.to_h do |version|
        found = version["colour"] && @values.name("color", version["colour"])
        [ number(version), (found unless Shopify::References.key(found) == Shopify::References.key(ShopValues::COMBO_COLOR)) ]
      end
    end

    # The shop has "Gray" and "Grey": one colour.
    def colour_key(colour) = Names.slug(colour).split("-").map { |word| word == "grey" ? "gray" : word }

    def unused_editions
      offered = @versions.select { |version| version["edition"] }
      return if offered.empty?

      parts = offered.map { |version| "#{version['edition'].truncate(60)} for #{label(version)}" }
      silent = @versions.select { |version| version["edition"].nil? && unnamed.include?(number(version)) }
      parts << "nothing for #{silent.map { |version| label(version) }.to_sentence}" if silent.any?
      "the photos name #{parts.to_sentence}: not used (#{edition_fault})"
    end

    def unused_colours
      offered = @versions.select { |version| version["colour"] }
      return if offered.empty?

      "the colours #{offered.map { |version| "#{version['colour'].truncate(60)} (#{label(version)})" }.join(', ')} were not used: #{colour_fault}"
    end

    def label(version) = "\"#{@labels[number(version)]}\""
  end
end
