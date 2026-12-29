module Imports
  # What code reads in one value of a supplier's option, by fixed rules and
  # against the shop's entries (Imports::ShopValues). Pure: it reads no
  # table and asks nobody.
  #
  #   VariantReading.scale("1:4 Deluxe", values)   # => ["1:4", "Deluxe"]
  #   VariantReading.new(values).call("Deluxe ver.") # => Value(edition: "Deluxe", color: nil, letter: nil)
  #
  # A value is, in this order: a spelling of an edition the shop has
  # ("Standard", "EX"), an edition of the shop by its exact name, a colour
  # of the shop by its exact name, or not read. A supplier's letter before
  # a value is filler like "ver." (owner, 2026-12-21, on #96: "bei 'A:
  # regular' und 'B: deluxe' will ich bei uns schon regular/deluxe sehen.
  # Aber wenn da jetzt A:Tokomaki, B:Sufolaki ist, dann soll er stattdessen
  # nur A/B verwenden"): "A: Regular" is Regular, with the letter noted;
  # "A: Tokomaki" and "A: Red apple" are not read. What code does not read is
  # not interpreted here: Imports::VariantProposal asks a model about it, or
  # leaves it to a person.
  class VariantReading
    # edition, color: the shop's entries code read in the value, by their
    # own names. letter: a letter the supplier put before the value ("A: Red
    # apple"), noted for the case that no edition of the shop fits.
    Value = Data.define(:edition, :color, :letter) do
      def read? = edition.present? || color.present?
    end

    # Words around a value that say nothing: "Regular ver.", "Version A", "Pink colour".
    FILLER = /\b(?:ver(?:sion)?|edition|colou?r)\b\.?/i
    # "A: Red apple", "B. Blue", "C) Gold", "D - Silver".
    LETTER = /\A([A-Za-z])\s*[:.)\-–—]\s*\S/
    # The letter with its separator, taken off before the rest is read
    # again: "A: Regular" -> "Regular".
    LABEL = /\A[A-Za-z]\s*[:.)\-–—]\s*/

    # What a value says beside the supplier's letter and the filler words, to
    # name and group the words the shop has no entry for (Admin::OptionWords,
    # #99), where #call read nothing.
    #   "Anime ver." -> "Anime", "A: Tokomaki" -> "Tokomaki", "X-Mas ver." -> "X-Mas"
    # A person reads it, so it keeps a word whole that #call takes apart: a
    # letter is a label only as Imports::VariantPair takes one ("D - Silver",
    # not "T-Shirt"), and a colour joined to a word stays ("Full-color").
    # nil where no word is left: nothing, a single letter, or numbers alone.
    def self.word(text)
      word = text.to_s.squish.sub(VariantPair::LABEL, "").gsub(WORD_FILLER, " ").gsub(/\(\s*\)|\[\s*\]/, " ")
      word = word.gsub(/\s+(?=[)\]])|(?<=[(\[])\s+/, "").squish.gsub(/\A[\s:,;.|\/\-–—]+|[\s:,;|\/\-–—]+\z/, "")
      word if word.match?(/\p{L}/) && !letter?(word)
    end
    WORD_FILLER = /(?<![\p{L}\d][\-–—])\b(?i:colou?r)\b|\b(?i:ver(?:sion)?|edition)\b\.?/
    private_constant :WORD_FILLER

    # Nothing but a single letter, or nothing.
    def self.letter?(text) = Shopify::References.key(text).to_s.match?(/\A[a-z]?\z/)

    # The scale a value states, and what is left of it to read:
    #   "1/6 Scale"   -> ["1:6", ""]
    #   "1:4 Deluxe"  -> ["1:4", "Deluxe"]
    #   "S plus"      -> ["S plus", ""]    only where the shop has the scale "S plus"
    #   "1:6 or 1:4"  -> [nil, "1:6 or 1:4"]
    # A scale that is not 1:N is taken only where the value is exactly the
    # name of the shop's entry (owner, 2026-12-14): it is stated or missing,
    # never estimated.
    def self.scale(text, values = nil)
      values ? values.scale_read(text) { read_scale(text, values) } : read_scale(text, nil)
    end

    # The scale of a listing's variant: its own, else the one scale its option
    # values state, else the listing's if it states exactly one. Several say
    # nothing about which of them a variant has. A scale nobody states is not
    # worked out from the height (owner, 2026-12-09), and a scale that is not
    # 1:N is taken only where a value is exactly the name of the shop's entry
    # (owner, 2026-12-14).
    def self.scale_of(supplier_variant, listing, values = nil)
      own = supplier_variant.scale.presence
      return own if own

      stated = VariantProposal.options_of(supplier_variant).filter_map { |_name, text| scale(text, values).first }.uniq
      return stated.first if stated.one?
      return nil if stated.any?

      listed = Normalization::Scale.parse_all(listing.scale)
      listed.first if listed.one?
    end

    def self.read_scale(text, values)
      text = text.to_s.squish
      scales = Normalization::Scale.parse_all(text)
      if scales.one?
        rest = text.gsub(Normalization::Scale::PATTERN, " ").gsub(/\b(?:scale|size)\b/i, " ").squish
        return [ scales.first, rest.gsub(/\A[\s:,\-–—|\/]+|[\s:,\-–—|\/]+\z/, "") ]
      end
      return [ nil, text ] if scales.any? || values.nil?

      named = values.name("scale", text) || values.name("scale", text.gsub(/\b(?:scale|size)\b/i, " ").squish)
      named && !ShopValues.ratio?(named) ? [ named, "" ] : [ nil, text ]
    end
    private_class_method :read_scale

    # labels: whether a supplier's letter before a value is filler (#96,
    # BB). false reads a value as before it was: for the step's earlier
    # shapes (Steps::ProposeVariantValues#alternate_fingerprints) and for an
    # option whose variants hold what the labels would change
    # (VariantProposal: a first proposal only).
    def initialize(values, labels: true)
      @values = values
      @labels = labels
    end

    # text: the value without its scale (VariantReading.scale).
    def call(text)
      text = text.to_s.squish
      letter = text[LETTER, 1]&.upcase
      forms = [ text, text.gsub(FILLER, " ").squish ]
      forms.concat(labelled(text)) if letter && @labels
      edition = forms.lazy.filter_map { |form| @values.name("edition", form) }.first
      color = forms.lazy.filter_map { |form| @values.name("color", form) }.first unless edition
      Value.new(edition: edition, color: color, letter: letter)
    end

    private

    # The rest after a supplier's letter, as it stands and without the
    # filler words; nothing where the rest is itself a single letter
    # ("A-B" is no edition B).
    def labelled(text)
      rest = text.sub(LABEL, "")
      plain = rest.gsub(FILLER, " ").squish
      [ rest, plain ].reject { |form| self.class.letter?(form) }
    end
  end
end
