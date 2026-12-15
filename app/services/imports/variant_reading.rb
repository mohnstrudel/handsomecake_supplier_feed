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
  # of the shop by its exact name, or not read. What code does not read is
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

    # The scale a value states, and what is left of it to read:
    #   "1/6 Scale"   -> ["1:6", ""]
    #   "1:4 Deluxe"  -> ["1:4", "Deluxe"]
    #   "S plus"      -> ["S plus", ""]    only where the shop has the scale "S plus"
    #   "1:6 or 1:4"  -> [nil, "1:6 or 1:4"]
    # A scale that is not 1:N is taken only where the value is exactly the
    # name of the shop's entry (owner, 2026-12-14): it is stated or missing,
    # never estimated.
    def self.scale(text, values = nil)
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

    def initialize(values)
      @values = values
    end

    # text: the value without its scale (VariantReading.scale).
    def call(text)
      text = text.to_s.squish
      plain = text.gsub(FILLER, " ").squish
      letter = text[LETTER, 1]&.upcase
      edition = @values.name("edition", text) || @values.name("edition", plain)
      color = (@values.name("color", text) || @values.name("color", plain)) unless edition
      Value.new(edition: edition, color: color, letter: letter)
    end
  end
end
