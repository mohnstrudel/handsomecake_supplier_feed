module Imports
  # The product title of the shop:
  #
  #   Franchise - Character | 1:6 Resin Statue | by Studio
  #   Franchise - Character | 1:4/1:6 Resin Statues | by Studio
  #
  # A part that is not known is left out; nothing is put in its place. The
  # theme ("Train Conductor") is not part of a title unless it is needed to
  # tell two statues apart.
  module Title
    module_function

    def build(character:, franchise: nil, theme: nil, scales: [], material: Material::DEFAULT, studio: nil)
      character = character.to_s.squish
      return nil if character.empty?

      scales = sorted(scales)
      subject = theme.present? ? "#{character} (#{theme.to_s.squish})" : character
      [
        [ franchise.to_s.squish.presence, subject ].compact.join(" - "),
        [ scales.join("/").presence, "#{material} #{scales.size > 1 ? 'Statues' : 'Statue'}" ].compact.join(" "),
        ("by #{studio.to_s.squish}" if studio.present?)
      ].compact.join(" | ")
    end

    # Largest statue first: 1:4 before 1:6.
    def sorted(scales)
      Array(scales).filter_map { |scale| scale.to_s[/\A1:(\d+)\z/, 1]&.to_i }.uniq.sort.map { |denominator| "1:#{denominator}" }
    end
  end
end
