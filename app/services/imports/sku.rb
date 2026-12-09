module Imports
  # The SKU of a variant:
  #
  #   studio-character[-theme][-n.0][-colour][-edition][-x-to-y]
  #   ane-studio-reze                      the product has one variant
  #   ane-studio-reze-deluxe-1-to-4        its variants differ in edition and scale
  #   ane-studio-reze-2.0                  another statue of the character by the studio
  #
  # Lower case, single hyphens, the edition directly before the scale, the
  # scale last. Studio and character must be known: a SKU is never built from
  # a guess. Everything after them is there to tell things apart and is given
  # only where it does: colour, edition and scale where the variants of the
  # product differ in them (Imports::SkuAssignment decides that), the theme
  # where another statue of the character would have the same SKU, and a
  # number ("2.0", "3.0") where there is no theme to tell the two apart.
  module Sku
    # Part of the input of the step that assigns SKUs: raise it with every
    # change of the rule, so that prepared products get their SKUs again.
    VERSION = "2026-12-09.3".freeze

    module_function

    def build(studio:, character:, edition: nil, scale: nil, theme: nil, color: nil, sequel: nil)
      required = [ studio, character ].map { |part| Names.slug(part) }
      return nil if required.any?(&:empty?)

      # A part that is given and cannot be written would be missing where it
      # is needed to tell two variants apart.
      edition_part = Names.slug(edition)
      denominator = scale.to_s[/\A1:(\d+)\z/, 1]
      return nil if (edition.present? && edition_part.empty?) || (scale.present? && denominator.nil?)

      [ *required, Names.slug(theme).presence, ("#{sequel.to_i}.0" if sequel), Names.slug(color).presence, edition_part.presence, ("1-to-#{denominator}" if denominator) ].compact.join("-")
    end
  end
end
