module Imports
  # Turns what a person typed into a form into values of prepared fields.
  # Only fields that were submitted are looked at, and only those whose value
  # differs from the present one come out: saving a form without touching a
  # field does not lock it.
  #
  #   form = Imports::CorrectionForm.for_product(prepared, params)
  #   form.errors      # => [ "Release date: not a date." ]
  #   form.attributes  # => { "character" => "Satoru Gojo" }
  #
  # .for_version_lines reads the lines that say what a variant's letter
  # stands for: its attributes are { label => text }. shown: what the page
  # showed in each field, { label => text }; keep: the labels of a person's
  # lines the form confirms as they are, and "label/language" for a person's
  # line in another language. translations and translations_shown: the same
  # two for the other languages, { language => { label => text } }, read into
  # #translations. #refused has, in the same form, what a person wrote
  # beside an English line that is another by now: it is not saved, and the
  # page keeps it for them.
  class CorrectionForm
    TEXT = %w[title character theme studio material warehouse_location].freeze
    VARIANT_TEXT = %w[name edition color sku].freeze
    # A variant's edition, colour and scale are the shop's entries (owner,
    # 2026-12-14): a changed value must be one, and the entry's own name is
    # stored. An unchanged value is not checked, so that another field can
    # still be saved; without a reading of the shop nothing is refused for it.
    SHOP_FIELDS = { "edition" => [ "edition", "Edition", "editions" ], "color" => [ "color", "Colour", "colours" ], "scale" => [ "scale", "Scale", "scales" ] }.freeze
    SIDES = %w[height width depth].freeze
    COPY_PARTS = %w[heading paragraph features].freeze
    SCALE = /\A1:\d{1,3}(\.\d)?\z/
    PRICE = /\A\d{1,6}([.,]\d{1,2})?\z/
    NUMBER = /\A\d{1,4}([.,]\d{1,2})?\z/
    LIMIT = 255
    # What a field is called where a person reads it, where its name says
    # something else.
    NAMES = { "manual_shipping_cost_eur" => "shipping cost", "first_image_sha256" => "first image in the shop", "second_image_sha256" => "second image (hover)" }.freeze

    attr_reader :attributes, :translations, :refused, :errors

    def self.for_product(prepared, input) = new(prepared, input).tap(&:read_product)
    def self.for_variant(variant, input, values = ShopValues.new) = new(variant, input, values: values).tap(&:read_variant)
    def self.for_version_lines(prepared, input, shown: {}, keep: [], translations: {}, translations_shown: {})
      new(prepared, input).tap do |form|
        keep = Array(keep).map(&:to_s)
        form.read_version_lines(shown.to_h.stringify_keys, keep)
        form.read_line_translations(translations.to_h.deep_stringify_keys, translations_shown.to_h.deep_stringify_keys, keep)
      end
    end
    def self.name_of(field) = NAMES.fetch(field.to_s) { field.to_s.humanize.downcase }

    def initialize(record, input, values: nil)
      @record = record
      @values = values
      @input = input.to_h.deep_stringify_keys
      @attributes = {}
      @translations = {}
      @refused = {}
      @errors = []
    end

    def valid? = errors.empty?

    # The English lines the translations were written for, { label => text }.
    def translated_lines = @translations.values.flat_map(&:keys).uniq.index_with { |label| line_text(@input[label]) }

    def read_product
      TEXT.each { |name| take(name, text(@input[name])) if @input.key?(name) }
      take("franchise_id", franchise) if @input.key?("franchise_id")
      take("release_date", date("Release date", @input["release_date"])) if @input.key?("release_date")
      take("edition_size", whole("Edition size", @input["edition_size"])) if @input.key?("edition_size")
      %w[dimensions packed_size].each { |name| measurements(name) if @input[name].is_a?(Hash) }
      take("copy", copy(@input["copy"])) if @input["copy"].is_a?(Hash)
      copy_translations if @input["translations"].is_a?(Hash)
      # A date a person set is the date: it has no other basis.
      @attributes["release_date_basis"] = (@attributes["release_date"] ? "manual" : nil) if @attributes.key?("release_date")
    end

    def read_variant
      VARIANT_TEXT.each { |name| take(name, shop_value(name, text(@input[name]))) if @input.key?(name) }
      if @input.key?("scale")
        scale = text(@input["scale"])
        ratio = scale&.tr("/", ":")
        shop = scale && @values&.read? && @values.name("scale", scale)
        if scale && !ratio.match?(SCALE) && !shop
          @errors << (@values&.read? ? shop_refusal("scale", scale) : "Scale: write it as 1:4.")
        elsif (wanted = shop_value("scale", shop || ratio)) != :invalid && wanted != @record.scale
          @attributes["scale"] = wanted
        end
      end
      take("price_eur", price(@input["price_eur"])) if @input.key?("price_eur")
      # An empty field enters nothing: it is no shipping cost of 0.
      take("manual_shipping_cost_eur", shipping(@input["manual_shipping_cost_eur"])) if @input.key?("manual_shipping_cost_eur")
    end

    # What the labels of the product's variants stand for (#117): the
    # texts of the labels its active variants hold, { label => text or nil },
    # only those a person changed: a field that holds what the page showed
    # (shown) was not touched and locks nothing, also where a run wrote
    # another line since; without that, those that differ from the line
    # there is. A text is one line of at most PreparedVersionLine::LIMIT
    # characters: a longer one is refused, never cut.
    def read_version_lines(shown, keep)
      present = @record.version_lines.index_by(&:label)
      variants = @record.active_variants.to_a
      VersionLines.labels(variants.map(&:edition)).each do |label|
        next unless @input.key?(label)

        value = line_text(@input[label])
        row = present[label]
        if value && value.size > PreparedVersionLine::LIMIT
          @errors << "Line #{label}: at most #{PreparedVersionLine::LIMIT} characters (it has #{value.size})."
        elsif shown.key?(label) && line_text(shown[label]) == value
          # As the page showed it: nobody touched the field, whatever the
          # row holds by now. A person's line whose label moved is theirs
          # again only where the form says so.
          @attributes[label] = value if row && keep.include?(label) && VersionLines.outdated?(row, variants)
        elsif row&.text != value
          @attributes[label] = value
        end
      end
    end

    # The lines in the other languages, { language => { label => text or nil } }:
    # as for the English ones, only the fields a person changed. A field
    # shows the line there is of the present English one, or a person's of
    # an earlier one, which the form confirms only where it says so. What a
    # person writes or confirms is a translation of the English line that
    # stood beside it in the form; where the product has another by now (a
    # run, another tab), it is refused.
    def read_line_translations(input, shown, keep)
      present = @record.version_lines.index_by(&:label)
      labels = VersionLines.labels(@record.active_variants.map(&:edition))
      PreparedVersionLine::LANGUAGES.each do |language, name|
        fields, showed = [ input, shown ].map { |given| given[language].is_a?(Hash) ? given[language] : {} }
        (labels & fields.keys).each do |label|
          value = line_text(fields[label])
          row = present[label]
          if value && value.size > PreparedVersionLine::LIMIT
            @errors << "Line #{label} (#{name}): at most #{PreparedVersionLine::LIMIT} characters (it has #{value.size})."
          elsif showed.key?(label) && line_text(showed[label]) == value
            take_translation(language, label, value) if row&.translation_outdated?(language) && keep.include?("#{label}/#{language}")
          elsif value != (row&.translation_outdated?(language) ? row.translations.dig(language, "text") : row&.translation(language))
            take_translation(language, label, value)
          end
        end
      end
    end

    def line_text(value) = value.is_a?(String) ? value.squish.presence : nil

    private

    # The entry's own name for a changed edition, colour or scale, or
    # :invalid with a message where the shop has no such entry.
    def shop_value(name, value)
      return value unless SHOP_FIELDS.key?(name) && value && @values&.read? && value != @record.public_send(name)

      found = @values.name(name, value)
      return found if found

      @errors << shop_refusal(name, value)
      :invalid
    end

    def shop_refusal(name, value)
      _kind, label, plural = SHOP_FIELDS.fetch(name)
      "#{label}: \"#{value.truncate(60)}\" is not one of the shop's #{plural}. Choose one from the list, or create it in Shopify and read the shop's entries again."
    end

    def take(name, value)
      return if value == :invalid

      @attributes[name] = value unless @record.public_send(name) == value
    end

    def text(value)
      value.is_a?(String) ? value.squish.truncate(LIMIT, omission: "").presence : nil
    end

    def franchise
      id = text(@input["franchise_id"])
      return nil if id.nil?
      return id.to_i if id.match?(/\A\d+\z/) && Franchise.exists?(id: id.to_i)

      @errors << "Franchise: not one of the shop's franchises."
      :invalid
    end

    def date(label, value)
      value = text(value) or return nil

      Date.iso8601(value)
    rescue Date::Error
      @errors << "#{label}: not a date (YYYY-MM-DD)."
      :invalid
    end

    def whole(label, value)
      value = text(value) or return nil
      return value.to_i if value.match?(/\A\d{1,7}\z/)

      @errors << "#{label}: not a whole number."
      :invalid
    end

    def price(value)
      value = text(value) or return nil
      return BigDecimal(value.tr(",", ".")) if value.match?(PRICE)

      @errors << "Price: an amount in EUR such as 549 or 549.00."
      :invalid
    end

    def shipping(value)
      value = text(value) or return nil
      return BigDecimal(value.tr(",", ".")) if value.match?(PRICE)

      @errors << "Shipping cost: an amount in EUR, 0 or more, such as 250 or 250.00."
      :invalid
    end

    # Centimetres, as the supplier's measurements are stored. The supplier's
    # own wording ("raw") belongs to the supplier's value and is not kept
    # with a person's.
    def measurements(name)
      sides = SIDES.index_with { |side| text(@input[name][side]) }
      if sides.values.compact.any? { |value| !value.match?(NUMBER) }
        return @errors << "#{name.humanize}: centimetres as numbers, such as 42 or 42.5."
      end

      numbers = sides.compact.transform_values { |value| number(value) }
      present = @record.public_send(name).to_h.slice(*SIDES)
      return if numbers == present.transform_values { |value| number(value.to_s) }

      @attributes[name] = numbers.empty? ? nil : numbers.merge("unit" => "cm")
    end

    def number(text)
      value = BigDecimal(text.tr(",", "."))
      value.frac.zero? ? value.to_i : value.to_f
    end

    def copy(input)
      parts = {
        "heading" => text(input["heading"]),
        "paragraph" => input["paragraph"].to_s.gsub(/\s+/, " ").strip.presence,
        "features" => input["features"].to_s.lines.map(&:squish).reject(&:empty?)
      }
      parts["heading"].nil? && parts["paragraph"].nil? && parts["features"].empty? ? nil : parts
    end

    def take_translation(language, label, value)
      present = @attributes.fetch(label) { @record.version_lines.detect { |row| row.label == label }&.text }
      into = @input.key?(label) && line_text(@input[label]) == present ? @translations : @refused
      (into[language] ||= {})[label] = value
    end

    def copy_translations
      present = @record.translations.to_h
      languages = Ai::Prompts::Translation::LANGUAGES.keys & @input["translations"].keys
      wanted = present.merge(languages.index_with { |language| copy(@input["translations"][language].to_h) }).compact
      take("translations", wanted.presence)
    end
  end
end
