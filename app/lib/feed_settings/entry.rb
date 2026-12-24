module FeedSettings
  # One setting as the settings page and its show page present it: the value
  # in effect and its source, the value saved on the page, Heroku's value
  # where the page would not accept it, and, for a setting read when a
  # process starts, what this process started with.
  #
  # A secret, a seeding note and a personal value are "set" or "not set",
  # never a value, a part of one or its length.
  Entry = Data.define(:definition, :source, :shown, :saved, :heroku_set, :heroku_shown, :heroku_refusal, :started, :started_at) do
    delegate :key, :label, :group, :description, :owner?, :start?, :personal?, :secret?, :movable?, :stays, to: :definition

    def self.for(definition)
      return stays(definition) unless definition.movable?

      key = definition.key
      source = FeedSettings.source(key)
      heroku = FeedSettings.heroku(key).to_s.strip
      refusal = (Types.cast(definition, heroku).errors.first if heroku.present?)
      new(
        definition: definition, source: source, shown: shown(definition, effective(definition)), saved: saved_text(definition),
        heroku_set: heroku.present?, heroku_shown: (heroku.truncate(200) if heroku.present? && !definition.personal?),
        heroku_refusal: refusal, started: (Started.value(key) if Started.recorded?(key)), started_at: (Started.at(key) if Started.recorded?(key))
      )
    end

    def self.stays(definition)
      set = FeedSettings.heroku(definition.key).to_s.strip.present?
      shown = definition.value_shown? && set ? FeedSettings.heroku(definition.key) : (set ? "set" : "not set")
      new(definition: definition, source: (set ? :heroku : :default), shown: shown, saved: nil, heroku_set: set, heroku_shown: nil,
          heroku_refusal: nil, started: nil, started_at: nil)
    end

    # The value in effect: for a setting read at the start, what this process
    # started with where that was recorded.
    def self.effective(definition)
      return Started.value(definition.key) if definition.start? && Started.recorded?(definition.key)

      reader = definition.reader
      reader.respond_to?(:call) ? reader.call : FeedSettings.public_send(reader)
    end

    def self.shown(definition, value)
      return (value.blank? ? "not set" : "set") if definition.personal?

      text(definition, value)
    end

    # A value as text, whatever it is: for the page, shown only where it is
    # not personal (.shown).
    def self.text(definition, value)
      case value
      when nil then definition.key == "AI_FALLBACK_MODEL" ? "none" : "not set"
      when Array then value.empty? ? "none" : value.join(", ")
      when BigDecimal, Float then Types.format_number(value)
      when ActiveSupport::TimeZone then value.tzinfo.name
      when Date then value.iso8601
      else value.to_s
      end
    end

    def self.saved_text(definition)
      value = Store.value(definition.key)
      return nil if value.nil?

      definition.personal? ? "set" : value
    end

    def saved? = !saved.nil?
    def invalid? = source == :page_invalid
    # Heroku's value is set and the page would not take it: read as before.
    def heroku_refused? = source == :heroku && heroku_refusal.present?

    # A setting read at the start whose saved value differs from what this
    # process started with: it takes effect after the next restart.
    def waits_for_restart? = start? && started && source == :page && started.to_s != FeedSettings.raw(key).to_s

    def source_text
      { page: "page", page_invalid: "default (the saved value is no longer accepted)", heroku: "Heroku", default: "default" }.fetch(source)
    end

    def default_text = definition.default.presence || "none"
    def accepts_text = definition.movable? ? definition.accepts_text : ""

    # Whether a search finds it: by key, label or description, or by the
    # sentence the page shows of it (in_short).
    def matches?(query, in_short: nil)
      query.blank? || [ key, label, description, in_short ].compact.any? { |text| text.downcase.include?(query.downcase) }
    end
  end
end
