module Imports
  # The SKU of a variant:
  #
  #   studio-character[-theme][-colour]-edition[-x-to-y]
  #   wq-studio-mikasa-ackermann-regular-1-to-4
  #
  # Lower case, single hyphens, the edition directly before the scale, the
  # scale last. Studio, character and edition must be known: a SKU is never
  # built from a guess. A variant without a known scale has none in its SKU.
  # Theme and colour appear only where they are needed to tell variants or
  # statues apart.
  module Sku
    module_function

    def build(studio:, character:, edition:, scale: nil, theme: nil, color: nil)
      required = [ studio, character, edition ].map { |part| Names.slug(part) }
      return nil if required.any?(&:empty?)

      denominator = scale.to_s[/\A1:(\d+)\z/, 1]
      return nil if scale.present? && denominator.nil?

      studio_part, character_part, edition_part = required
      [ studio_part, character_part, Names.slug(theme).presence, Names.slug(color).presence, edition_part, ("1-to-#{denominator}" if denominator) ].compact.join("-")
    end
  end
end
