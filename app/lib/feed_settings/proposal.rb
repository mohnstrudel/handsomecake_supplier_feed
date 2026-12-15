module FeedSettings
  # A change of a setting as its confirmation page names it (#76): the value
  # in effect and its source, the value that would be in effect afterwards
  # and from where, for a list the entries added and removed, what the value
  # does (Definition#effect), the shop's domain for a switch that names the
  # shop, and what a save would refuse. It reads only.
  Proposal = Data.define(:definition, :clear, :input, :before, :source, :after, :after_source, :added, :removed, :effect, :errors, :domain,
                         :apps_losing) do
    delegate :key, :label, :description, :personal?, :list?, to: :definition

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
        added: added, removed: removed, effect: (definition.effect_of(after) if result.ok?), errors: result.errors,
        domain: (FeedSettings.shopify_shop_domain if definition.shop), apps_losing: apps_losing(key, removed)
      )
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
    def shown(text) = personal? ? (text.nil? ? "not set" : "set") : (text || "none")
  end
end
