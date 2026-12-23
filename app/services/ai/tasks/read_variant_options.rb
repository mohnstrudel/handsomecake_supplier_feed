module Ai
  module Tasks
    # A model's reading of the option values code does not settle
    # (Prompts::VariantOptions), checked by code before anything follows
    # from it (owner, 2026-12-14; docs/AI.md, "The variant options"):
    #
    # 1. no refusal, and every asked value answered exactly once, no other;
    # 2. every edition and colour an entry of the shop (Imports::ShopValues),
    #    taken under the entry's own name;
    # 3. combines empty, or at least two other values of the option, none a
    #    combination itself;
    # 4. a letter is never the model's: an edition that is a single letter
    #    counts as none;
    # 5. the model was sure (SURE, a constant, never a setting);
    # 6. a colour is written in the listing: in the option values, or in a
    #    line of the supplier's description labelled with the value's
    #    letter that states the colour right after the label and no other
    #    colour of the shop (owner, 2026-12-21, #96, BD;
    #    ListingDescription#states_colour?);
    # 13. for an option whose versions were to be compared (owner,
    #    2026-12-15, #79): every value described once and no other, its
    #    photos among those shown, its lines of the supplier's description
    #    among those shown (owner, 2026-12-21, #96), the values it exceeds
    #    other values of the same option, and every fact one of the answers
    #    the question allows (#101);
    # 17. a version is stated by the description only where it names a
    #    line that was shown and that names the version
    #    (Imports::ListingDescription#naming): the model's word alone
    #    states nothing (#96). "identified_by: description" counts only
    #    there; otherwise it is recorded as "unclear".
    #
    # A fault of 1 to 3 or 13 means nothing of the answer is used (faults).
    # A failed 5 or 6 is a doubt: the values are used, and a person confirms
    # them (doubts). Whether the versions are told apart, and what follows
    # from them (checks 14 to 16), is Imports::VariantScope's; what a
    # variant gets is decided by Imports::VariantProposal.
    class ReadVariantOptions
      SURE = "high".freeze
      LETTER = /\A[A-Za-z]\z/

      # values: { [option, value] => { "edition", "colour", "combines", "certainty" } }
      # with the shop's names; nil where a fault of 1 to 3 was found.
      # faults: sentences. doubts: { "kind" => "certainty" | "colour",
      # "option", "value", "text" }. photos: how many were shown. versions:
      # { option => [ { "value", "photos", "identified_by", "base",
      # "backdrop", "extra_figures", "extra_parts", "lighting", "exceeds",
      # "certainty", "lines", "stated", "colour_only", "colour", "edition" } ]
      # } for the options compared; empty without. The last three are what
      # the photos may name for versions of the same contents (#101), as the
      # model wrote them, squished: whether a name is used, and whether it
      # is an entry at all, is Imports::VariantDifference's, and one that is
      # not is no fault. description: how many lines of the supplier's
      # description were shown.
      Result = Data.define(:values, :faults, :doubts, :cached, :photos, :versions, :description) do
        def initialize(values:, faults:, doubts:, cached:, photos:, versions: {}, description: 0) = super
      end
      VERSION_FIELDS = %w[identified_by base backdrop extra_figures extra_parts lighting certainty].freeze
      NAMED_FIELDS = %w[colour edition].freeze

      def initialize(client:, model: FeedSettings.ai_variant_model)
        @client = client
        @model = model
      end

      # options: the options asked about (Imports::VariantProposal::Option).
      # values: Imports::ShopValues. photos: image parts (Ai::Photos), only
      # for an option that mixes an edition with another value or one whose
      # versions are compared. photo_values: [option, value] of a mixed
      # option whose colour may come from the photos rather than the words.
      # compare: the numbers of the options whose versions are described.
      # description: the supplier's description as code cut it
      # (Imports::ListingDescription), or nil.
      def call(product, title:, options:, values:, photos: [], photo_values: [], compare: [], description: nil)
        @options = options
        @values = values
        @title = title.to_s
        @photo_values = photo_values
        @photos_shown = photos.any?
        @compare = photos.any? ? compare : []
        @description = description&.any? ? description : nil
        @lines_shown = @description ? @description.size : 0
        request = Prompts::VariantOptions.request(
          title: title, options: options, editions: values.names("edition"), colours: values.names("color"), model: @model, photos: photos, compare: @compare,
          description: @description ? @description.lines : []
        )
        result = @client.call(request, product: product)
        if result.refused?
          return Result.new(
            values: nil, faults: [ "The model gave no reading of the option values (it refused)." ], doubts: [], cached: result.cached?, photos: photos.size,
            description: @lines_shown
          )
        end

        check(result.output, cached: result.cached?, photos: photos.size)
      end

      private

      def check(output, cached:, photos:)
        answers = Array(output.is_a?(Hash) ? output["values"] : nil).select { |answer| answer.is_a?(Hash) }
        faults = []
        asked = @options.flat_map { |option| option.values.map { |value| [ option.number, value.number ] } }
        given = answers.map { |answer| [ answer["option"], answer["value"] ] }
        missing = asked - given
        twice = given.tally.select { |_key, count| count > 1 }.keys
        other = given - asked
        faults << "The model's reading leaves out #{named(missing)}." if missing.any?
        faults << "The model's reading answers #{named(twice)} more than once." if twice.any?
        faults << "The model's reading names values that were not asked about (#{other.map { |pair| pair.join('.') }.join(', ')})." if other.any?
        return Result.new(values: nil, faults: faults, doubts: [], cached: cached, photos: photos, description: @lines_shown) if faults.any?

        values = answers.to_h { |answer| [ [ answer["option"], answer["value"] ], tidy(answer, faults) ] }
        combinations(values, faults)
        versions = versions(output, faults, photos)
        return Result.new(values: nil, faults: faults, doubts: [], cached: cached, photos: photos, description: @lines_shown) if faults.any?

        Result.new(values: values, faults: [], doubts: doubts(values), cached: cached, photos: photos, versions: versions, description: @lines_shown)
      end

      # The description of the versions (check 13): every value of a
      # compared option once, no other; photos and lines among those shown;
      # exceeds other values of the same option. Whether a version is
      # stated by the description is code's (check 17); whether it tells
      # anything is Imports::VariantScope's.
      # Where no option was to be compared, a description of versions is
      # not read at all (review of #79, F12).
      def versions(output, faults, photos)
        return {} if @compare.empty?

        described = Array(output.is_a?(Hash) ? output["versions"] : nil).select { |version| version.is_a?(Hash) }
        asked = @options.select { |option| @compare.include?(option.number) }.flat_map { |option| option.values.map { |value| [ option.number, value.number ] } }
        given = described.map { |version| [ version["option"], version["value"] ] }
        missing = asked - given
        twice = given.tally.select { |_key, count| count > 1 }.keys
        other = given - asked
        faults << "The model's description of the versions leaves out #{named(missing)}." if missing.any?
        faults << "The model's description of the versions describes #{named(twice)} more than once." if twice.any?
        faults << "The model's description of the versions names values that were not to be compared (#{other.map { |pair| pair.join('.') }.join(', ')})." if other.any?
        return {} if missing.any? || twice.any? || other.any?

        described.each_with_object({}) do |version, result|
          option, value = version["option"], version["value"]
          shown = Array(version["photos"])
          lines = Array(version["lines"])
          exceeds = Array(version["exceeds"])
          unless well_formed?(version)
            faults << "The model's description of #{named([ [ option, value ] ])} is not in the form the question asks for."
            next
          end
          compared = @options.detect { |candidate| candidate.number == option }
          numbers = compared.values.map(&:number)
          unless shown.all? { |number| number.is_a?(Integer) && number.between?(1, photos) } && shown.uniq.size == shown.size
            faults << "The model's description of #{named([ [ option, value ] ])} names photos that were not shown."
          end
          unless lines.all? { |number| number.is_a?(Integer) && number.between?(1, @lines_shown) } && lines.uniq.size == lines.size
            faults << "The model's description of #{named([ [ option, value ] ])} names lines of the description that were not shown."
          end
          unless exceeds.all? { |number| number.is_a?(Integer) && number != value && numbers.include?(number) } && exceeds.uniq.size == exceeds.size
            faults << "The model's description of #{named([ [ option, value ] ])} says it contains values that are not other values of the option."
          end
          fields = VERSION_FIELDS.index_with { |field| version[field].to_s }
          stated = stated?(compared.value(value), lines)
          fields["identified_by"] = "unclear" if fields["identified_by"] == "description" && !stated
          (result[option] ||= []) << { "value" => value, "photos" => shown, "exceeds" => exceeds, **fields, "lines" => lines, "stated" => stated, **shown_difference(version) }
        end
      end

      # Every fact is one of the answers the question allows, and the lists
      # are lists. Without it an answer that lacks a fact would read as
      # "the photos do not tell", and that ends with letters nobody has to
      # confirm (#101): it is no answer.
      def well_formed?(version)
        fields = Prompts::VariantOptions::SCHEMA.dig("properties", "versions", "items", "properties")
        VERSION_FIELDS.all? { |field| fields.dig(field, "enum").include?(version[field]) } && %w[photos lines exceeds].all? { |field| version[field].is_a?(Array) }
      end

      # What the model says the photos show of the difference (#101).
      def shown_difference(version)
        { "colour_only" => version["colour_only"].to_s, **NAMED_FIELDS.index_with { |field| version[field].to_s.squish.presence } }
      end

      # Check 17: one of the lines the model named was shown and names the
      # value, by its label or its own words.
      def stated?(value, lines)
        return false unless @description && value && lines.any?

        lines.intersect?(@description.naming(value.text))
      end

      # The shop's names for what the model named (check 2, 4).
      def tidy(answer, faults)
        key = [ answer["option"], answer["value"] ]
        edition = answer["edition"].to_s.squish.presence
        edition = nil if edition&.match?(LETTER)
        colour = answer["colour"].to_s.squish.presence
        found_edition = edition && @values.name("edition", edition)
        found_colour = colour && @values.name("color", colour)
        faults << lacks("edition", edition, key) if edition && found_edition.nil?
        faults << lacks("colour", colour, key) if colour && found_colour.nil?
        combines = Array(answer["combines"])
        { "edition" => found_edition, "colour" => found_colour, "combines" => combines, "certainty" => answer["certainty"].to_s }
      end

      def lacks(word, name, key)
        "The shop has no #{word} \"#{name.truncate(60)}\" for #{named([ key ])}: create it in Shopify and read the shop's entries again, or choose another."
      end

      # A combination names at least two other values of its option, none a
      # combination itself (check 3).
      def combinations(values, faults)
        values.each do |(option, value), answer|
          combines = answer["combines"]
          next if combines.empty?

          others = combines.uniq - [ value ]
          ok = combines.all?(Integer) && others.size == combines.size && others.size >= 2 &&
               others.all? { |number| values.key?([ option, number ]) && values.dig([ option, number ], "combines").empty? }
          faults << "The model's reading says #{named([ [ option, value ] ])} combines #{combines.join(', ')}, which is no set of other values of the option." unless ok
        end
      end

      # The model was sure of every value (check 5), and each colour is
      # written in the listing (check 6).
      def doubts(values)
        values.flat_map do |(option, value), answer|
          list = []
          if answer["certainty"] != SURE
            list << doubt("certainty", option, value, "The model was not sure of #{named([ [ option, value ] ])} (#{answer['certainty'].presence || 'no certainty'}).")
          end
          colour = answer["colour"]
          if colour && !written?(option, value, colour, values)
            list << doubt("colour", option, value, "The colour #{colour} of #{named([ [ option, value ] ])} is not written in the listing.")
          end
          list
        end
      end

      def doubt(kind, option, value, text) = { "kind" => kind, "option" => option, "value" => value, "text" => text }

      # The words of the colour's name stand in the value's own text; or in
      # the text of another value of the option that is no combination and
      # shares a label with it (a word that is one letter or a number: "A"
      # in "EX A" and "Regular A (red)"), where no other such value states
      # another colour. The colour of a value that names an edition beside
      # one that does not may come from the photos where they were shown,
      # or from the title (owner, 2026-12-14).
      def written?(option_number, value_number, colour, values)
        option = @options.detect { |candidate| candidate.number == option_number } or return false
        value = option.value(value_number) or return false
        wanted = words(colour)
        return true if contains?(words(value.text), wanted)
        return true if @photo_values.include?([ option_number, value_number ]) && (@photos_shown || title_names?(wanted))
        return true if described?(value, colour, wanted)

        labels = labels(value.text)
        return false if labels.empty?

        combined = ->(other) { values.dig([ option_number, other.number ], "combines").present? }
        others = option.values.reject { |other| other.number == value_number || combined.call(other) }.select { |other| labels.intersect?(labels(other.text)) }
        supporting = others.select { |other| contains?(words(other.text), wanted) }
        conflicting = others.select { |other| (@values.names("color") - [ colour ]).any? { |name| words(name) != wanted && contains?(words(other.text), words(name)) } }
        supporting.any? && conflicting.empty?
      end

      # A line of the supplier's description labelled with the value's
      # letter states the colour right after the label ("A: Red dress"),
      # and no other colour of the shop (#96, BD).
      def described?(value, colour, _wanted) = @description ? @description.states_colour?(value.text, colour, @values.names("color")) : false

      # The title is evidence for one colour only: a title that names more
      # than one of the shop's colours says nothing about which is whose.
      def title_names?(wanted)
        title = words(@title)
        named = @values.names("color").map { |name| words(name) }.uniq.select { |colour| contains?(title, colour) }
        # "Dark red" names one colour, not also "Red".
        named = named.reject { |colour| named.any? { |other| other != colour && contains?(other, colour) } }
        named.size <= 1 && contains?(title, wanted)
      end

      def words(text) = Imports::Names.slug(text).split("-").map { |word| word == "grey" ? "gray" : word }
      def labels(text) = words(text).select { |word| word.match?(/\A(?:[a-z]|\d+)\z/) }

      def contains?(haystack, needle)
        return false if needle.empty?

        haystack.each_cons(needle.size).any?(needle)
      end

      def named(keys)
        keys.map do |option_number, value_number|
          option = @options.detect { |candidate| candidate.number == option_number }
          value = option&.value(value_number)
          value ? "\"#{value.text.truncate(60)}\" (#{option.name})" : "value #{option_number}.#{value_number}"
        end.to_sentence
      end
    end
  end
end
