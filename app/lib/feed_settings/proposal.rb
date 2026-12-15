module FeedSettings
  # A change of a setting as its confirmation page names it (#76): the value
  # in effect and its source, the value that would be in effect afterwards
  # and from where, for a list the entries added and removed, what the value
  # does (Definition#effect), the shop's domain for a switch that names the
  # shop, and what a save would refuse. It reads only. A personal value is
  # named "a new value (not shown)": it stays in the form's hidden field.
  Proposal = Data.define(:definition, :clear, :input, :before, :source, :after, :after_source, :added, :removed, :effect, :errors, :domain,
                         :apps_losing) do
    delegate :key, :label, :description, :personal?, :list?, to: :definition

    HIDDEN = "a new value (not shown)".freeze

    def self.for(definition, input:, clear:, save:)
      key = definition.key
      result = save.check(key, input, clear: clear)
      before = Save.in_effect(definition)
      after = (save.proposed(key, input, clear: clear) if result.ok?)
      added = definition.list? ? split(after) - split(before) : []
      removed = definition.list? ? split(before) - split(after) : []
      new(
        definition: definition, clear: clear, input: (input.to_s.strip unless clear), before: before,
        source: Entry.for(definition).source_text, after: after, after_source: after_source(definition, clear),
        added: added, removed: removed, effect: (effect(definition, after) if result.ok?), errors: result.errors,
        domain: (FeedSettings.shopify_shop_domain if definition.shop), apps_losing: apps_losing(key, removed)
      )
    end

    # What the value does, in words that never hold a personal value.
    def self.effect(definition, after)
      definition.effect_of(definition.personal? && after ? HIDDEN : after)
    end

    def self.split(text) = text.to_s.split(",").map(&:strip).reject(&:empty?)

    def self.after_source(definition, clear)
      return "page" unless clear

      FeedSettings.heroku(definition.key).to_s.strip.present? ? "Heroku" : "default"
    end

    # The connected apps whose redirect URI points to a host the change takes out.
    def self.apps_losing(key, removed)
      return 0 unless key == "OAUTH_REDIRECT_HOSTS" && removed.any?

      Doorkeeper::Application.all.count { |app| app.redirect_uri.to_s.split.any? { |uri| removed.include?(host_of(uri)) } }
    end

    def self.host_of(uri)
      URI.parse(uri).host.to_s.downcase
    rescue URI::InvalidURIError
      nil
    end

    def refused? = errors.any?

    # The value a save would store, as Save stores it (`yes` is `true`); the
    # text as typed where it is refused; never a personal value.
    def new_value
      return HIDDEN if personal?
      return input.presence || "nothing" if refused?

      Types.cast(definition, input).value || "nothing"
    end
    def shown(text) = personal? ? (text.nil? ? "not set" : "set") : (text || "none")
  end
end
