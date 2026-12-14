module Imports
  # The SKU of a variant:
  #
  #   studio-character[-theme][-n.0][-colour][-edition][-x-to-y]
  #   ane-studio-reze                      the product has one variant
  #   ane-studio-reze-deluxe-1-to-4        its variants differ in edition and scale
  #   ane-studio-reze-2.0                  another statue of the character by the studio
  #   banxiao-studio-phrolova-combo        the combination of the other variants
  #   some-studio-some-statue-s-plus       a scale of the shop that is not 1:N
  #
  # Lower case, single hyphens, the edition directly before the scale, the
  # scale last. Studio and character must be known: a SKU is never built from
  # a guess. Everything after them is there to tell things apart and is given
  # only where it does: colour, edition and scale where the variants of the
  # product differ in them (Imports::SkuAssignment decides that), the theme
  # where another statue of the character would have the same SKU, and a
  # number ("2.0", "3.0") where there is no theme to tell the two apart.
  #
  # The colour "Combo (both)" of a combination is written "combo", and where
  # its edition is "Combo" or "Combo (both)" too, the word stands once
  # (owner, 2026-12-14). A scale of the form 1:N is written "1-to-N"; a
  # scale of the shop that is not (POP, S, S plus, S minus) is written as
  # its slug at the scale's place (owner, 2026-12-14).
  module Sku
    # Part of the input of the step that assigns SKUs: raise it with every
    # change of the rule, so that prepared products get their SKUs again.
    VERSION = "2026-12-14.1".freeze
    COMBO = "combo".freeze
    COMBO_COLOR = Names.slug(ShopValues::COMBO_COLOR)
    COMBO_EDITIONS = [ Names.slug(ShopValues::COMBO_EDITION), COMBO_COLOR ].freeze

    module_function

    # shop_scales: the shop's scales that are not 1:N (Imports::ShopValues);
    # such a scale is written only where it is one of them.
    def build(studio:, character:, edition: nil, scale: nil, theme: nil, color: nil, sequel: nil, shop_scales: [])
      required = [ studio, character ].map { |part| Names.slug(part) }
      return nil if required.any?(&:empty?)

      # A part that is given and cannot be written would be missing where it
      # is needed to tell two variants apart.
      edition_part = Names.slug(edition)
      color_part = Names.slug(color)
      scale_part = scale_part(scale, shop_scales)
      return nil if (edition.present? && edition_part.empty?) || (scale.present? && scale_part.empty?)

      if color_part == COMBO_COLOR
        color_part = COMBO
        edition_part = "" if COMBO_EDITIONS.include?(edition_part)
      end
      [ *required, Names.slug(theme).presence, ("#{sequel.to_i}.0" if sequel), color_part.presence, edition_part.presence, scale_part.presence ].compact.join("-")
    end

    # "1:6" -> "1-to-6", "S plus" -> "s-plus" where the shop has the scale
    # "S plus". Anything else cannot be written ("1:4.5", "large"): "" then.
    def scale_part(scale, shop_scales = [])
      denominator = scale.to_s[/\A1:(\d+)\z/, 1]
      return "1-to-#{denominator}" if denominator

      key = Shopify::References.key(scale)
      shop_scales.any? { |name| !ShopValues.ratio?(name) && Shopify::References.key(name) == key } ? Names.slug(scale) : ""
    end
  end
end
