module PlainWords
  # The stored text of the variants' gaps and doubts (variant_values_missing,
  # variant_values_unconfirmed) in plain sentences. The text is a row of
  # sentences code wrote (Imports::VariantProposal, VariantCompleteness,
  # VariantPair, Ai::Tasks::ReadVariantOptions), so it is read back sentence
  # by sentence; variants with the same problem are said once. Where a part
  # of it is not one of these sentences, the variants as they are now say
  # what is missing (VariantCompleteness); nil where they do not either.
  #
  # A sentence names a variant only where the stored text says that this
  # variant lacks something. What a text quotes beside it (the versions that
  # are settled, what the photos were compared with) names nobody.
  class Variants
    CHOOSE = "under #{VARIANTS}".freeze

    # Each sentence as it is stored. What is written into it stands in the
    # named groups; a text that comes from the supplier may hold anything.
    TEMPLATES = {
      entries_not_read: /The shop's editions and colours have not been read: read the shop's entries again\./,
      too_many: /The options have \d+ values to read, more than \d+: a person sets the variants\./,
      missing: /(?<names>"(?:(?!\. ).)+?") (?:has|have) no (?<kind>edition|colour|scale), which other variants have\./,
      alike: /(?<names>"(?:(?!\. ).)+?") would be alike: (?<values>.+?)\./,
      two_values: /Variant "(?<name>.+?)": (?<options>(?:(?!\. ).)+?) each give an? (?<kind>edition|colour); a variant has one\./,
      no_entry_for_variant: /Variant "(?<name>.+?)": the shop has no edition "(?<entry>.+?)"\./,
      no_entry: /The shop has no (?<kind>edition|colour) "(?<entry>.+?)" for "(?<name>.+?)" \((?:(?!\. ).)+?\): create it in Shopify and read the shop's entries again, or (?:set the variant|choose another)\./,
      no_letter: /(?:(?!\. ).)+?: no edition of the shop fits "(?<name>.+?)", and the shop has no edition "(?<entry>.+?)" to letter it with: create it in Shopify and read the shop's entries again, or set the variant\./,
      pair_entry: /The shop has no edition "(?<entry>.+?)", which (?:the variants? )?(?<names>.+?) would get \(.+?\)\. Create the edition ".+?" in Shopify and read the shop's entries again, or set the edition of (?:this variant|these variants) yourself\./,
      pair_letters: /The shop's letters A to Z are used up before ".+?" \(.+?\): set the edition of (?:the variants? )?(?<names>.+?) yourself\./,
      pair_together: /The variants of this listing get these editions together: until then (?:every variant keeps what it has|none has one)\./,
      pair_disagree: /The editions of this listing's variants do not agree on a letter: .+? Until then every variant keeps what it has\./,
      pair_open: /The variants? (?<names>.+?) (?:has|have) no edition yet\. The other variants got theirs from two options .+? yourself; the others keep theirs\./,
      pair_not_combined: /The options (?<names>".+?") were not combined into editions such as "Regular A": .+?\. Set the edition of each variant yourself\./,
      waits_for_entry: /(?<option>(?:(?!\. ).)+?): (?<about>(?:(?!\. ).)+?), and the shop has no edition (?<entries>"[^"]+"(?: or "[^"]+")*): create it in Shopify and read the shop's entries again, or set the variants\./,
      waits_for_photo: /(?<option>(?:(?!\. ).)+?): a photo of the listing waits for a person's decision, so the versions (?<names>".+?") were not compared in all photos: .+?, or set the editions\./,
      waits_for_person: /(?<option>(?:(?!\. ).)+?): (?<about>.+?): a person sets the editions?(?<colour> and the colour)?\./,
      doubt_everywhere: /The model was not sure of "(?<name>.+?)" \((?:(?!\. ).)+?\) \([^()]*\)\. Every variant has this value: a person sets the edition\./,
      doubt: /The model was not sure of "(?<name>.+?)" \((?:(?!\. ).)+?\) \([^()]*\)\./,
      doubt_colour: /The colour (?<entry>(?:(?!\. ).)+?) of "(?<name>.+?)" \((?:(?!\. ).)+?\) is not written in the listing\./,
      doubt_colours: /The variants with "(?<name>.+?)" \((?:(?!\. ).)+?\) hold different colours: (?<entries>.+?)\./,
      doubt_kept: /The (?<kind>edition|colour) (?<entry>(?:(?!\. ).)+?) of "(?<name>.+?)" was in doubt, and this run did not confirm it\./,
      unread: /The model gave no reading of the option values \(it refused\)\.|The model's (?:reading|description) (?:(?!\. ).)+?\./,
      proposed: /Proposed: .+\z/m
    }.freeze

    # Sentences that are said once for all their variants, and what has to
    # agree for it; every other sentence stands alone.
    SAME = {
      missing: %w[kind], two_values: %w[kind options], no_entry_for_variant: %w[entry], no_entry: %w[kind entry], no_letter: %w[entry], pair_entry: %w[entry],
      pair_letters: [], pair_open: [], pair_together: [], doubt: [], doubt_colour: [], doubt_kept: %w[kind], unread: []
    }.freeze

    # What says why a variant lacks its edition or colour, and names it.
    CAUSES = %i[two_values no_entry_for_variant no_entry no_letter pair_entry pair_open waits_for_photo].freeze

    Part = Data.define(:kind, :found) do
      def [](name) = found[name.to_s]
      # The quoted names of a group, or of the whole sentence.
      def names(group = :names)
        text = self[group].to_s
        list = text.scan(/"(.+?)"(?=, | and | \(|\z)/).flatten
        list.empty? && text.present? ? [ text.delete('"') ] : list
      end
    end

    # The sentences of the stored text, or nil. c: a PlainWords::Context.
    def self.call(text, c) = new(text.to_s.strip, c).call || new(gaps_now(c), c).call

    # What the variants lack as they are now, in the words of the stored text.
    def self.gaps_now(c)
      return "" if c.prepared.nil?

      offered = c.prepared.variants.reject { |variant| variant.withdrawn? || variant.excluded? }
      Imports::VariantCompleteness.gaps(offered.map { |variant| [ variant.supplier_variant&.name.presence || variant.name.presence || variant.variant_key, variant.attributes.slice("edition", "color", "scale") ] }).join(" ")
    end

    def initialize(text, c)
      @c = c
      @names = hard_names
      @text = @names.each_with_index.reduce(text) { |hidden, (name, index)| hidden.gsub(name, "⟦#{index}⟧") }
      @dead = {}
    end

    def call
      parts = read(0)
      return nil if parts.blank?

      one_todo(needed(grouped(parts)).filter_map { |kind, own| public_send(:"say_#{kind}", own) }).map { |sentence| sentence.with(says: shown(sentence.says), todo: shown(sentence.todo)) }.presence
    end

    def say_entries_not_read(_parts) = say("The shop's editions and colours are not known yet.", "Press #{READ_ENTRIES} #{CHOOSE}.")
    def say_too_many(_parts) = say("The supplier offers too many options to read them automatically.", "Choose edition, colour and scale of each variant #{CHOOSE}.")

    def say_missing(parts)
      names = parts.flat_map(&:names)
      kind = parts.first[:kind]
      say("#{PlainWords.quoted(names)} #{has(names)} no #{kind}, but other variants have one.", "Choose #{the(names, kind)} #{CHOOSE}.")
    end

    def say_alike(parts)
      names = parts.first.names
      who = names.uniq.one? ? "The variants with the name \"#{names.first}\"" : PlainWords.quoted(names)
      values = parts.first[:values]
      says = "#{who} would look the same in the shop#{": #{names.size == 2 ? 'both' : 'all'} are \"#{values}\"" unless values == 'nothing tells them apart'}."
      say(says, "Give them different editions, colours or scales #{CHOOSE}.")
    end

    def say_two_values(parts)
      names = parts.map { |part| part[:name] }
      kind = parts.first[:kind]
      options = parts.first[:options].split(" and ")
      says = "#{PlainWords.quoted(names)} #{has(names)} no clear #{kind}: #{'both ' if options.size == 2}#{PlainWords.quoted(options)} could name it."
      say(says, "Choose #{the(names, kind)} #{CHOOSE}.")
    end

    def say_no_entry_for_variant(parts) = lacking("edition", parts.first[:entry], parts.map { |part| part[:name] })
    def say_no_entry(parts) = lacking(parts.first[:kind], parts.first[:entry], parts.map { |part| part[:name] })
    def say_pair_entry(parts) = lacking("edition", parts.first[:entry], parts.flat_map(&:names))

    def say_no_letter(parts)
      return say("The shop's letters A to Z are used up.", "Choose the edition of #{PlainWords.quoted(parts.map { |part| part[:name] })} #{CHOOSE}.") if parts.first[:entry] == "beyond Z"

      lacking("edition", parts.first[:entry], parts.map { |part| part[:name] })
    end

    def say_pair_letters(parts)
      names = parts.flat_map(&:names)
      say("The shop's letters A to Z are used up.", "Choose #{the(names, 'edition', named: true)} #{CHOOSE}.")
    end

    # What it adds is not a problem of its own: the sentence before it says what is missing.
    def say_pair_together(_parts) = nil

    def say_pair_disagree(_parts)
      say("The edition letters do not match: each version needs one letter of its own.", "Choose the edition of each variant #{CHOOSE}.")
    end

    def say_pair_open(parts)
      names = parts.flat_map(&:names)
      say("#{PlainWords.quoted(names)} #{has(names)} no edition yet.", "Choose #{the(names, 'edition')} #{CHOOSE}.")
    end

    def say_pair_not_combined(parts)
      say("The options #{PlainWords.quoted(parts.first.names)} together do not give clear editions.", "Choose the edition of each variant #{CHOOSE}.")
    end

    def say_waits_for_entry(parts)
      entries = parts.first[:entries].scan(/"([^"]+)"/).flatten
      many = entries.size > 1
      say("The shop has no #{many ? 'editions' : 'edition'} #{PlainWords.quoted(entries)} for the option \"#{parts.first[:option]}\".",
          "Create #{many ? 'them' : 'it'} in Shopify with exactly #{many ? 'these names' : 'this name'}, then press #{READ_ENTRIES}. Or choose other editions #{CHOOSE}.")
    end

    def say_waits_for_photo(parts)
      say("#{PlainWords.quoted(parts.first.names)} could not be compared, because a photo still needs your decision.",
          "Decide on the photo under \"Gallery\", or choose the editions #{CHOOSE}.")
    end

    # Why code left the option open is not said for sure of one variant: the
    # variants without an edition are named by the sentence that says so.
    def say_waits_for_person(parts)
      part = parts.first
      kind = part[:colour] ? "edition and colour" : "edition"
      say("The #{kind} of the option \"#{part[:option]}\" #{part[:colour] ? 'are' : 'is'} not clear.", "Choose the #{kind} of each variant #{CHOOSE}.")
    end

    def say_doubt_everywhere(parts)
      say("The AI was not sure what \"#{parts.first[:name]}\" means, and every variant has it.", "Choose the edition of each variant #{CHOOSE}.")
    end

    def say_doubt(parts) = say("The AI was not sure what #{PlainWords.quoted(parts.map { |part| part[:name] })} #{parts.one? ? 'means' : 'mean'}.", check)

    def say_doubt_colour(parts)
      said = parts.map { |part| "\"#{part[:entry]}\" for \"#{part[:name]}\"" }.to_sentence
      say("The supplier does not write #{parts.one? ? 'the colour' : 'the colours'} #{said}.", check)
    end

    def say_doubt_colours(parts) = say("The variants with \"#{parts.first[:name]}\" have different colours: #{parts.first[:entries]}.", check)

    def say_doubt_kept(parts)
      said = parts.map { |part| "\"#{part[:entry]}\" for \"#{part[:name]}\"" }.to_sentence
      say("The #{parts.first[:kind].pluralize(parts.size)} #{said} #{parts.one? ? 'is' : 'are'} still not certain.", check)
    end

    def say_unread(_parts) = say("The AI could not read the supplier's options reliably.", "Choose edition and colour of each variant #{CHOOSE}.")
    def say_proposed(_parts) = nil

    private

    # Names of the product's options and variants that would be cut when the
    # text is read back: with a quotation mark ("12\" Version"), or with a
    # full stop ("Ver. B"). Something that has neither stands for them
    # meanwhile. The longest first, since one may be a part of another.
    def hard_names
      return [] if @c.prepared.nil?

      # Read with the variants by the page and the list (their supplier_variant), so that no row asks for them.
      variants = @c.prepared.variants.to_a
      listed = variants.filter_map(&:supplier_variant)
      names = [ *listed, *variants ].flat_map { |variant| [ variant.name, variant.variant_key ] } + listed.flat_map { |variant| variant.options.to_h.to_a.flatten }
      names.flat_map { |name| [ name.to_s, *name.to_s.split(%r{ [|/] }) ] }.map(&:strip).uniq.select { |name| name.size > 1 && name.match?(/"|\.(?:\s|\z)/) }.sort_by { |name| -name.size }
    end

    def shown(text) = text&.gsub(/⟦(\d+)⟧/) { @names.fetch($1.to_i) }

    # What only follows from something said already of the same variants is
    # left out: that they have no edition where the sentence before says why,
    # why they have none where the names of those without are there, and that
    # they look alike while all but one of them are open.
    def needed(groups)
      kinds = groups.map(&:first)
      named = groups.flat_map { |kind, own| CAUSES.include?(kind) ? own.flat_map { |part| caused(part) } : [] }
      lacking = groups.flat_map { |kind, own| kind == :missing ? own.flat_map(&:names) : [] }
      without = groups.flat_map { |kind, own| kind == :missing ? [ own.first[:kind] ] : [] }
      about = groups.flat_map { |kind, own| kind == :waits_for_person ? own.map { |part| part[:about] } : [] }
      open = ->(name) { [ name, *name.split(" | ") ].any? { |value| named.include?(value) } }
      waits = ->(name) { [ name, *name.split(" | ") ].any? { |value| about.any? { |text| text.include?("\"#{value}\"") } } }
      groups.reject do |kind, own|
        names = own.flat_map(&:names).uniq if %i[missing alike].include?(kind)
        case kind
        when :alike then kinds.include?(:entries_not_read) || names.count { |name| !lacking.include?(name) && !open.call(name) && !waits.call(name) } <= 1 && (named + lacking + about).any?
        when :missing then names.all?(&open)
        when :waits_for_person then without.include?("edition") || (own.first[:colour] && without.include?("colour"))
        when :pair_not_combined then kinds.include?(:two_values)
        end
      end
    end

    # The variants, or the option values, a sentence of CAUSES is about.
    def caused(part) = [ part[:name], *(part.names if part.found["names"]) ].compact

    # Several problems that are all settled by choosing in the same table ask for that once.
    def one_todo(sentences)
      choices = sentences.select { |sentence| sentence.todo.to_s.match?(/\A(?:Choose|Give them) .+ under #{Regexp.escape(VARIANTS)}\.\z/) }
      return sentences if choices.map(&:todo).uniq.size < 2

      todo = "Choose edition, colour and scale #{CHOOSE}, so that no two variants look the same."
      sentences.map { |sentence| choices.include?(sentence) ? sentence.with(todo: todo) : sentence }
    end

    # The text from there on as a row of these sentences, or nil. The
    # shortest sentence that lets the rest be read is the right one: a
    # supplier's text inside it may look like the end of another.
    def read(from)
      return [] if from >= @text.size
      return nil if @dead[from]

      found = TEMPLATES.filter_map { |kind, pattern| match = @text.match(/\G#{pattern}(?=\s|\z)/, from) and [ kind, match ] }
      found.sort_by { |_kind, match| match.end(0) }.each do |kind, match|
        after = @text.index(/\S/, match.end(0)) || @text.size
        rest = read(after)
        return [ Part.new(kind: kind, found: match.named_captures), *rest ] if rest
      end
      @dead[from] = true
      nil
    end

    # The parts that say the same of different variants, together, in the order of the text.
    def grouped(parts)
      parts.group_by { |part| [ part.kind, SAME.key?(part.kind) ? part.found.values_at(*SAME.fetch(part.kind)) : part ] }.map { |(kind, _same), own| [ kind, own ] }
    end

    def say(says, todo) = Sentence.new(says: says, todo: todo)
    def has(names) = names.uniq.one? ? "has" : "have"

    # "its edition" or "their editions"; named: with the variants' names.
    def the(names, kind, named: false)
      return "the #{kind} of #{PlainWords.quoted(names)}" if named

      names.uniq.one? ? "its #{kind}" : "their #{kind.split(' and ').map(&:pluralize).join(' and ')}"
    end

    def lacking(kind, entry, names)
      say("The shop has no #{kind} \"#{entry}\", which #{PlainWords.quoted(names)} #{names.uniq.one? ? 'needs' : 'need'}.",
          "Create the #{kind} \"#{entry}\" in Shopify, then press #{READ_ENTRIES}. Or choose another one #{CHOOSE}.")
    end

    def check = @c.accept("Check edition and colour #{CHOOSE}", "they are right")
  end
end
