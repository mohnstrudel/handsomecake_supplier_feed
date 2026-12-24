module Imports
  # The lines of a listing's stored description a model may be shown, cut
  # by code (owner, 2026-12-21, #96; docs/IMPORT.md, "Variants"). Pure: it
  # reads the text it is given and writes nothing. `products.description`
  # stays as the supplier wrote it, so the feed keeps delivering that; the
  # cut is the import layer's.
  #
  #   description = Imports::ListingDescription.new(product.description, boilerplate: adapter.description_boilerplate)
  #   description.lines          # => ["*Configuration", "- Head sculpt *1 (Sage Mode, serious expression)", …]
  #   description.naming("EX")   # => [19]
  #
  # Whole lines in the supplier's order, none rewritten or joined: a line
  # that is cut is evidence the model lacks, never wrong evidence. A line
  # is cut, in this order, where it is
  # 1. a table row (the parser flattens every table to "cell | cell");
  # 2. a line with a money amount (Ai::MoneyAmounts), or a currency word
  #    beside a number ("79 USD", "79usd", "RMB 500"; CURRENCY);
  # 3. a "Label: value" line whose label is a price, a deposit, a month of
  #    the payment plan, an edition size, a scale or a release time
  #    (LABELS);
  # 4. a line that names a price, payment, shipping, stock, a quantity or
  #    a release (PAYMENT_OR_SHIPPING; RELEASE only beside a time);
  # 5. a standing line of the supplier (the adapter's
  #    description_boilerplate).
  # The question about the variants is shown no price and no stock
  # (AGENTS.md, "Changing the model work"). A word is matched whole, case
  # ignored: a cut only drops evidence, so the lists err on the side of
  # cutting.
  class ListingDescription
    # The bounds: constants, never a setting.
    MAX_LINES = 60
    LIMIT = 2_500
    LINE_LIMIT = 300

    TABLE_ROW = / \| /
    # A closed list of words: a line with one of them is about a price,
    # payment, shipping, stock or a quantity, never about what a version
    # contains. Each has an example in the spec.
    PAYMENT_OR_SHIPPING = /
      \b(?:
        shipping | ships | delivery | arrival | eta | deadline |
        prices? | cost | total | balance | deposits? | payments? | invoices? | refunds? | refundable |
        monthly | per\smonth | instal{1,2}ments? | layaway | paypal | klarna | bank\stransfer |
        stock | sold\sout | units\sleft | quantity | pieces
      )\b
    /xi
    # "Release" and "releases" only on a line that also names a time: "Wind
    # Release: Rasenshuriken" names an attack, "Releases in Q3 2027" a date.
    RELEASE = /\breleases?\b(?=.*(?:\d|\bq[1-4]\b|\b(?:tba|tbd|date|time|soon|month|year|spring|summer|autumn|fall|winter)\b))/i
    # A currency word beside a number, glued or not: "79 USD", "79usd",
    # "USD40", "500 RMB", "40 US dollars".
    CURRENCY_WORD = /(?:usd|us\s+dollars?|dollars?|euros?|eur|cny|rmb|yuan|gbp|jpy|yen)/i
    CURRENCY = /\d\s*#{CURRENCY_WORD}\b|\b#{CURRENCY_WORD}\s*\d/i
    # A bullet or a dash before a line's label.
    BULLET = /[\s*•·●▪◆★☆\-–—]*/
    # Labels whose value is a fact of rule 1 or a payment.
    LABELS = /
      \A#{BULLET}
      (?:
        (?:full\s|total\s|retail\s|original\s|final\s)?price | deposit | (?:remaining\s)?balance |
        (?:first|second|third|fourth|fifth|sixth|final|last|\d+(?:st|nd|rd|th))\smonth |
        edition\ssize | limited\s(?:edition\s)?(?:size|quantity) | es |
        scale |
        (?:estimated\s)?release(?:\stime|\sdate|\speriod)? | eta
      )
      \s*[:：]
    /xi

    # The label forms that name a value by its letter L, a closed list
    # (each with an example in the spec; a form is added only with one):
    # "A: …", "B. …", "C) …", "D - …", as VariantReading::LETTER reads an
    # option value;
    # Not "e.g. …" or "i.e. …": an abbreviation, no letter.
    LETTER_LABEL = /\A#{BULLET}(?!(?:e\.g|i\.e)\.)(?<letter>[A-Za-z])\s*[:.)\-–—](?:\s*(?<rest>\S.*))?\z/i
    # "Version A", "Ver. B: …", "Edition C", the filler words of
    # VariantReading::FILLER before the letter;
    FILLER_LABEL = /\A#{BULLET}#{VariantReading::FILLER}\s*(?<letter>[A-Za-z])(?=[\s:.)\-–—]|\z)\s*[:.)\-–—]?(?:\s*(?<rest>\S.*))?\z/
    # "A ver.: …", "B version", "C edition - …": the letter before "ver.",
    # "version" or "edition", followed by a separator or the end of the
    # line. Not a label: "A version with LED is also available".
    LETTER_FILLER_LABEL = /\A#{BULLET}(?<letter>[A-Za-z])\s+(?:ver(?:sion)?|edition)\b\.?\s*(?:[:)\-–—]\s*(?<rest>\S.*)?|\z)/i
    LABEL_FORMS = [ LETTER_LABEL, FILLER_LABEL, LETTER_FILLER_LABEL ].freeze
    # A value whose letter is a letter followed by what it adds: "B (with
    # LED)" is B.
    PARENTHESISED = /\A([A-Z])\s*\(/

    # The letter a supplier's option value is labelled with, or nil: a bare
    # letter after the filler words ("A", "Version B"), a supplier's
    # letter ("A: Red apple"), or a letter before a parenthesis ("B (with
    # LED)").
    def self.letter_of(text)
      text = text.to_s.squish
      bare = Shopify::References.key(text.gsub(VariantReading::FILLER, " ")).to_s
      return bare.upcase if bare.match?(/\A[a-z]\z/)

      (text[VariantReading::LETTER, 1] || text[PARENTHESISED, 1])&.upcase
    end

    # The description of a supplier's listing, with the standing lines its
    # supplier's adapter names: the import layer has no branch of its own
    # per supplier.
    def self.for(product)
      adapter = product.supplier&.adapter
      boilerplate = adapter && Suppliers::Registry.known?(adapter) ? Suppliers::Registry.adapter_class(adapter).description_boilerplate : []
      new(product.description, boilerplate: boilerplate)
    end

    attr_reader :lines, :stored

    # text: the stored description. boilerplate: the supplier's standing
    # lines, as patterns (Suppliers::BaseAdapter.description_boilerplate).
    def initialize(text, boilerplate: [])
      @boilerplate = Array(boilerplate)
      @stored = text.to_s.split(/\r?\n/).map(&:squish).reject(&:empty?)
      @kept = @stored.reject { |line| cut?(line) }
      @lines = bounded(@kept)
    end

    # The same kept lines for the description prompt (#100), which writes
    # from the supplier's prose: a long line is not cut at LINE_LIMIT. At
    # most MAX_LINES lines and LIMIT characters in all; the line that passes
    # LIMIT is cut at a word and ends with "…". `lines` stays as it is: the
    # inputs of the analysis and the variant question hold by it.
    def long_lines = @long_lines ||= whole(@kept)

    def any? = lines.any?
    def size = lines.size

    # Why a line is cut, or nil where it is kept.
    def cut_reason(line)
      if line.match?(TABLE_ROW) then :table_row
      elsif Ai::MoneyAmounts.find(line).any? || line.match?(CURRENCY) then :money_amount
      elsif line.match?(LABELS) then :label
      elsif line.match?(PAYMENT_OR_SHIPPING) || line.match?(RELEASE) then :payment_or_shipping
      elsif @boilerplate.any? { |pattern| line.match?(pattern) } then :boilerplate
      end
    end

    def cut?(line) = !cut_reason(line).nil?

    # The numbers (from 1) of the lines that name a value: by its letter as
    # a label (LABEL_FORMS), or where the value's own words stand in the
    # line, whole and in their order ("Pink" is not named by "Pinkish"). A
    # bare letter is no word: "A" is named only by a label, never by the
    # article in "A stunning statue".
    def naming(value)
      letter = self.class.letter_of(value)
      wanted = value_words(value)
      lines.each_with_index.filter_map do |line, index|
        index + 1 if (letter && label(line) == letter) || (wanted && contains?(words(line), wanted))
      end
    end

    # What the lines labelled with this letter say after the label, each
    # squished; empty where no line is.
    def worded(letter)
      letter = letter.to_s.upcase
      lines.filter_map { |line| (match = labelled(line)) && match[:letter].upcase == letter ? match[:rest].to_s.squish : nil }
    end

    # The numbers of the lines labelled with this letter.
    def labelled_lines(letter)
      letter = letter.to_s.upcase
      lines.each_with_index.filter_map { |line, index| index + 1 if label(line) == letter }
    end

    # The letter a line is labelled with, or nil.
    def label(line) = labelled(line)&.[](:letter)&.upcase

    # Every letter its lines are labelled with: what tells a list of
    # versions ("A: … / B: …") from a list of parts that goes on past the
    # letters of the versions (Imports::VersionLines, #117).
    def labels = lines.filter_map { |line| label(line) }.uniq

    # Whether a line labelled with the value's letter states this colour
    # right after the label, filler words aside, and no other of the shop's
    # colours (#96, BD): "A: Red", "A: Red dress", "B - Blue version" do;
    # "A: Regular statue on a red base" and "A: Red or blue dress" do not.
    # "Dark red" is one colour, not also "Red". colours: the shop's.
    def states_colour?(value, colour, colours)
      letter = self.class.letter_of(value) or return false
      wanted = colour_words(colour)
      return false if wanted.empty?

      others = colours.map { |name| colour_words(name) }.reject { |other| other.empty? || other == wanted || contains?(wanted, other) }
      worded(letter).any? do |rest|
        said = colour_words(rest.gsub(VariantReading::FILLER, " "))
        said.first(wanted.size) == wanted && others.none? { |other| contains?(said, other) }
      end
    end

    private

    def labelled(line) = LABEL_FORMS.lazy.filter_map { |form| line.match(form) }.first

    # Whole lines, each at most LINE_LIMIT characters, up to MAX_LINES and
    # LIMIT characters in all; the rest is left out.
    def bounded(kept)
      total = 0
      kept.each_with_object([]) do |line, result|
        line = line[0, LINE_LIMIT]
        break result if result.size >= MAX_LINES || total + line.size > LIMIT

        total += line.size
        result << line
      end
    end

    def whole(kept)
      room = LIMIT
      kept.first(MAX_LINES).each_with_object([]) do |line, result|
        if line.size > room
          # No half word, unless a text without a space is all there is.
          result << line.truncate(room, separator: " ", omission: "…") if result.empty? || line[0, room].include?(" ")
          break result
        end
        room -= line.size
        result << line
      end
    end

    # The value's own words, without the filler words and without a
    # supplier's letter before it; nil where nothing but letters and
    # numbers is left.
    def value_words(value)
      text = value.to_s.squish
      text = text.sub(/\A[A-Za-z]\s*[:.)\-–—]\s*/, "") if text.match?(VariantReading::LETTER)
      list = words(text.gsub(VariantReading::FILLER, " "))
      list if list.any? { |word| word.match?(/[a-z]{2}/) }
    end

    def words(text) = Names.slug(text).split("-")
    def colour_words(text) = words(text).map { |word| word == "grey" ? "gray" : word }

    def contains?(haystack, needle) = haystack.each_cons(needle.size).any?(needle)
  end
end
