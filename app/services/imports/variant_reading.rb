module Imports
  # What distinguishes one variant of a supplier's listing: its scale, its
  # edition, its colour. Read from the supplier's options by fixed rules. An
  # option value that fits none of them is reported, not interpreted.
  class VariantReading
    Reading = Data.define(:scale, :scale_basis, :edition, :color, :unresolved, :dimensions) do
      def name = [ edition, color, scale ].compact.join(" / ").presence
    end

    DEFAULT_EDITION = "Regular".freeze
    # Other words suppliers use for an edition the shop has.
    EDITION_SYNONYMS = { "standard" => "Regular", "normal" => "Regular", "dx" => "Deluxe", "ex" => "Exclusive" }.freeze
    COLORS = {
      "black" => "Black", "white" => "White", "red" => "Red", "blue" => "Blue", "green" => "Green", "pink" => "Pink",
      "purple" => "Purple", "yellow" => "Yellow", "orange" => "Orange", "brown" => "Brown", "grey" => "Grey", "gray" => "Grey",
      "gold" => "Gold", "golden" => "Gold", "silver" => "Silver", "transparent" => "Transparent", "clear" => "Transparent"
    }.freeze
    COLOR_MODIFIERS = %w[dark light].freeze
    # Words around a value that say nothing: "Regular ver.", "Version A", "Pink colour".
    FILLER = /\b(?:ver(?:sion)?|edition|colou?r)\b\.?/i

    def initialize(editions: FeedSettings.import_editions, scales: FeedSettings.import_scales)
      @editions = editions.to_h { |edition| [ edition.downcase, edition ] }
      @scales = scales
    end

    def call(product, variant)
      scale = variant.scale.presence
      editions = []
      colors = []
      unresolved = []

      variant.options.to_h.each do |name, value|
        text = value.to_s.squish
        if (stated = only_a_scale(text))
          scale ||= stated
        elsif (edition = edition(text))
          editions << edition
        elsif (color = color(text))
          colors << color
        else
          unresolved << { "name" => name.to_s, "value" => text }
        end
      end

      scale, basis = scale_of(product, variant, scale)
      Reading.new(
        scale: scale, scale_basis: basis, edition: one_edition(editions, unresolved), color: colors.uniq.one? ? colors.first : nil,
        unresolved: unresolved + conflicts("edition", editions) + conflicts("colour", colors),
        dimensions: variant.dimensions.presence || product.dimensions.presence
      )
    end

    private

    def only_a_scale(text)
      scales = Normalization::Scale.parse_all(text)
      return nil unless scales.one?

      text.gsub(Normalization::Scale::PATTERN, " ").gsub(/\b(?:scale|size)\b/i, " ").strip.empty? ? scales.first : nil
    end

    def edition(text)
      word = text.gsub(FILLER, " ").squish.downcase
      @editions[word] || (@editions[EDITION_SYNONYMS[word].to_s.downcase] if EDITION_SYNONYMS.key?(word))
    end

    def color(text)
      words = text.gsub(FILLER, " ").squish.downcase.split
      return nil if words.empty? || words.size > 2 || !COLORS.key?(words.last)
      return nil unless words[0...-1].all? { |word| COLOR_MODIFIERS.include?(word) }

      [ *words[0...-1].map(&:capitalize), COLORS.fetch(words.last) ].join(" ")
    end

    # No option at all is the regular edition. An option nobody could read
    # may well be the edition: then it is not known.
    def one_edition(editions, unresolved)
      return editions.first if editions.uniq.one?

      editions.empty? && unresolved.empty? ? DEFAULT_EDITION : nil
    end

    def conflicts(kind, values)
      values.uniq.size > 1 ? [ { "name" => kind, "value" => values.uniq.join(" / ") } ] : []
    end

    # The variant's own scale, else the listing's if it states exactly one,
    # else an estimate from the height.
    def scale_of(product, variant, scale)
      return [ scale, "stated" ] if scale

      listed = Normalization::Scale.parse_all(product.scale)
      return [ listed.first, "stated" ] if listed.one?

      # A listing with several scales says nothing about which one a variant
      # without its own measurements has.
      dimensions = listed.empty? ? (variant.dimensions.presence || product.dimensions) : variant.dimensions
      estimate = ScaleEstimate.call(height_cm(dimensions), scales: @scales)
      estimate ? [ estimate, "estimated" ] : [ nil, nil ]
    end

    def height_cm(dimensions)
      dimensions.to_h["height"] if dimensions.to_h["unit"] == "cm"
    end
  end
end
