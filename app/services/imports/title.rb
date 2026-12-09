module Imports
  # The product title of the shop:
  #
  #   Franchise - Character | 1:6 Resin Statue | by Studio
  #   Franchise - Character | 1:4/1:6 Resin Statues | by Studio
  #   Franchise - Character 2.0 | 1:6 Resin Statue | by Studio
  #
  # A part that is not known is left out; nothing is put in its place. The
  # theme ("Train Conductor") is not part of a title unless it is needed to
  # tell two statues apart, and the number ("2.0") stands where the SKU
  # carries one (owner, 2026-12-09): for another statue of the character
  # that no theme tells apart.
  module Title
    module_function

    def build(character:, franchise: nil, theme: nil, sequel: nil, scales: [], material: Material::DEFAULT, studio: nil)
      character = character.to_s.squish
      return nil if character.empty?

      scales = sorted(scales)
      subject = theme.present? ? "#{character} (#{theme.to_s.squish})" : character
      subject = "#{subject} #{sequel.to_i}.0" if sequel
      [
        [ franchise.to_s.squish.presence, subject ].compact.join(" - "),
        [ scales.join("/").presence, "#{material} #{scales.size > 1 ? 'Statues' : 'Statue'}" ].compact.join(" "),
        ("by #{studio.to_s.squish}" if studio.present?)
      ].compact.join(" | ")
    end

    # The title in another language of the shop, as its existing products
    # have it: "1:6 Resin-Statue | von Studio", "Statue en résine 1:6 | par
    # Studio". Names are not translated. A title that is not built like the
    # ones of build (a person wrote it) is returned as it is.
    WORDS = {
      "de" => { by: "von", materials: {} },
      "fr" => { by: "par", materials: { "Resin" => "résine" } }
    }.freeze
    DESCRIPTION = /\A(?:(?<scales>\d+:\d+(?:\/\d+:\d+)*) )?(?<material>.+) (?<noun>Statues?)\z/

    def localize(title, language)
      words = WORDS[language.to_s] or return title
      parts = title.to_s.split(" | ")
      index = parts.index { |part| part.match?(DESCRIPTION) && !part.start_with?("by ") }
      return title unless index

      match = parts[index].match(DESCRIPTION)
      plural = match[:noun] == "Statues"
      parts[index] =
        if language.to_s == "fr"
          [ plural ? "Statues" : "Statue", "en", words[:materials].fetch(match[:material], match[:material]), match[:scales] ].compact.join(" ")
        else
          [ match[:scales], "#{match[:material]}-#{plural ? 'Statuen' : 'Statue'}" ].compact.join(" ")
        end
      parts.map { |part| part.sub(/\Aby /, "#{words[:by]} ") }.join(" | ")
    end

    # Largest statue first: 1:4 before 1:6.
    def sorted(scales)
      Array(scales).filter_map { |scale| scale.to_s[/\A1:(\d+)\z/, 1]&.to_i }.uniq.sort.map { |denominator| "1:#{denominator}" }
    end
  end
end
