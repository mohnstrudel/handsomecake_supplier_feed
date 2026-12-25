module Imports
  module Successors
    # What the titles of a product's listing and of a new listing say beyond
    # the listing's state, the studio and the character: the first evidence
    # of a successor pair (owner, 2026-12-13, on #68: "first compare the
    # title, and where there is doubt, the photos in a second step; mostly
    # the title will be enough"). Compared by its parts, not as a whole. A
    # pure function of two titles and two names: no query, no model, no
    # request. No model compares titles.
    #
    # Each title, in this order:
    # 1. the text as Normalization::Text.matchable reads it;
    # 2. the markers of the listing's state are taken out (STATE): pre-order,
    #    in stock, sold out, out of stock. Brackets go with the punctuation;
    #    a tag in brackets that says anything else keeps its words;
    # 3. every scale is one word ("1:6"): "1/6" and "1:6" are one, "1/4" is
    #    another;
    # 4. the words (Names.slug): "2.0" is "2" and "0";
    # 5. named: whether the title names the new listing's character, by its
    #    words or by its letters without spaces;
    # 6. the new listing's studio and character are taken out, in any order
    #    and in either spelling (words, or letters without spaces: "LingYue"
    #    and "Ling Yue"), with the generic words of a studio's name
    #    (Names::STUDIO_WORDS). The names are the new listing's alone, the
    #    ones the rule found to agree with the product's, so the same words
    #    are taken out of both titles; a word only the old listing's own
    #    names have stays;
    # 7. GLUE is taken out;
    # 8. two spellings of one word become one (EQUAL: DX is Deluxe);
    # 9. what is left: the words, each once, sorted.
    #
    # The title carries where both titles name the character and the same
    # words are left. It differs where a word is left on one side only (a
    # scale, an edition, a version, a theme, a part): a person decides then,
    # whatever the photos or the model say (owner, 2026-12-13). Where the
    # same words are left but a title does not name the character, the
    # title says nothing and the photos decide as in #20.
    #
    # STATE, GLUE and EQUAL are closed lists: a word is added only with an
    # example in the spec that shows what it is for, and never a letter, a
    # number, an edition, a version, a size, a part or a kind.
    module Titles
      VERSION = "1".freeze
      STATE = /(?<![a-z0-9])(?:pre[\s-]?orders?|in[\s-]?stock|sold[\s-]?out|out[\s-]of[\s-]stock)(?![a-z0-9])/
      GLUE = %w[statue statues scale ver version edition with the and of].freeze
      # Two spellings of one word, as the leftover words are compared (owner,
      # 2026-12-13, on #68). It grows by a change of the code.
      EQUAL = { "dx" => "deluxe", "ex" => "exclusive" }.freeze

      # left: the words left of each title ("old", "new"); named: whether
      # each title names the character.
      Result = Data.define(:left, :named) do
        def carries? = named.values.all? && !differs?
        def differs? = left["old"] != left["new"]
        def named? = named.values.all?

        # successor_candidates.evidence["title"]
        def to_h = { "version" => VERSION, "carries" => carries?, "left" => left, "named" => named }
      end

      module_function

      # old_listing: the listing of the product of the shop; new_listing:
      # the new listing, whose studio and character are taken out.
      def call(old_listing, new_listing)
        names = [ new_listing.studio, new_listing.character ]
        old_words = words(old_listing.original_title)
        new_words = words(new_listing.original_title)
        Result.new(
          left: { "old" => left(old_words, *names), "new" => left(new_words, *names) },
          named: { "old" => named?(old_words, new_listing.character), "new" => named?(new_words, new_listing.character) }
        )
      end

      # Steps 1 to 4.
      def words(title)
        text = Normalization::Text.matchable(title).tr("∶", ":").gsub(STATE, " ")
        scales = Normalization::Scale.parse_all(text)
        scales + Names.slug(text.gsub(Normalization::Scale::PATTERN, " ")).split("-").reject(&:empty?)
      end

      # Whether every word of the character is among the words, or the
      # words hold its letters without spaces. A name without Latin letters
      # or digits is never named.
      def named?(words, character) = spelled?(words, Names.slug(character).split("-"), Names.compact(character))

      # The same of a name read before: its words and its letters.
      def spelled?(words, name, letters)
        return false if name.empty?

        (name - words).empty? || runs(words, letters).any?
      end

      # Steps 6 to 9. A word of the names is taken out as often as the names
      # hold it, less what a run took out already, and no more: the second
      # "D" of "Monkey D. Luffy Ver.D" and the second "Dragon" of "Dragon
      # Studio Messmer Dragon" stay, since a letter or a word that comes
      # again may tell two statues apart.
      def left(words, studio, character) = left_without(words, names(studio, character))

      # What step 6 takes out, of a studio and a character: the keys their
      # words may spell together, and how often the names hold each word.
      def names(studio, character)
        [ [ Names.studio_key(studio), Names.compact(studio), Names.compact(character) ], (Names.slug(studio).split("-") + Names.slug(character).split("-")).tally ]
      end

      # Steps 6 to 9 for names read before (#names).
      def left_without(words, names)
        keys, budget = names.first, names.last.dup
        taken = keys.flat_map { |key| runs(words, key) }.uniq
        taken.each { |index| budget[words[index]] -= 1 if budget[words[index]].to_i.positive? }
        (words.each_index.to_a - taken).filter_map do |index|
          word = words[index]
          if budget[word].to_i.positive?
            budget[word] -= 1
            next
          end
          EQUAL.fetch(word, word) unless Names::STUDIO_WORDS.include?(word) || GLUE.include?(word)
        end.uniq.sort
      end

      # The positions of the first words that, one after another, spell the
      # key: "ling", "yue" for "lingyue". Only the first such run: a name
      # that comes again in a title is a word of its own.
      def runs(words, key)
        return [] if key.blank?

        words.each_index.each do |start|
          next unless key.start_with?(words[start])

          stop = (start...words.size).find { |index| words[start..index].join.length >= key.length }
          return (start..stop).to_a if stop && words[start..stop].join == key
        end
        []
      end
    end
  end
end
