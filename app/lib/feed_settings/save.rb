require "openssl"

module FeedSettings
  # The one way a value is written to `settings` and `setting_changes` (#76,
  # part 2; docs/ENVIRONMENT.md, "The settings page"): a value saved on the
  # settings page, a value cleared there or by `bin/rails settings:clear`, and
  # a value taken over from Heroku. Setting and SettingChange refuse a write
  # that does not come from here.
  #
  # A save checks, under one lock for every save and in one transaction:
  #
  # * who: an administrator that still exists; for an owner switch one that
  #   is marked as owner now and gave the password again (password:,
  #   checked here by FeedSettings::Reauth, before the lock: a wrong one is
  #   counted, and after five in fifteen minutes none is checked), with the
  #   basis (the digest of the row the page was shown with) and, for a
  #   switch that names the shop, the domain the page named. The task
  #   clears and does nothing else.
  # * the value: strictly what the page accepts (FeedSettings::Types),
  #   refused, never clamped; a model with a price for today.
  # * a switch saved in production only (AGENTS.md: never in a development
  #   environment): in production, or against the stand-ins of the specs.
  # * the guards, on the values that would be in effect afterwards: APP_HOST
  #   keeps the host of the request, the shop's domain does not move once
  #   the app holds a product of the shop or wrote to it, the shop of the
  #   drafts is the configured one, and the pairs that must agree.
  #
  # Then it writes the row (or removes it), one setting_changes row, and
  # after the commit one `settings.changed` event; nothing else: no job, no
  # request, no run. A personal value is kept in `settings` only: the change
  # and the event say who and when, never the value.
  class Save
    Result = Data.define(:key, :errors, :change) do
      def ok? = errors.empty?
      def changed? = !change.nil?
      def message = errors.join("; ")
      # The password was wrong, or too many were: nothing else was checked.
      def reauth_failed? = errors.any? { |error| Reauth::MESSAGES.include?(error) }
    end

    # Raised inside a takeover's savepoint where the copy would change what
    # is in effect: the savepoint is rolled back.
    class Changed < StandardError; end

    # One advisory lock for every save: saves are rare, and the guards read
    # other keys than the one saved.
    LOCK = 7_607_601
    OWNER_ONLY = "Only an administrator marked as owner may change an owner switch, on its confirmation page with the password " \
                 "(bin/rails admin:owner marks one).".freeze
    STALE = "The setting changed since this page was shown: look at it again.".freeze
    OTHER_SHOP = "The shop's domain is not the one the page named: look at the page again.".freeze
    MIGRATION = "Another shop is a migration, not a setting: the app holds a product of the shop or has written to it.".freeze
    PRODUCTION_ONLY = "is saved in production only, never in a development environment (AGENTS.md).".freeze

    class << self
      # Whether a write of Save is under way in this thread: Setting and
      # SettingChange refuse to be written otherwise.
      def writing? = ActiveSupport::IsolatedExecutionState[:feed_settings_save] == true

      # The digest of the row a page was shown with: changed by every save
      # and every clearing of the key. Keyed with the app's secret, so that
      # the digest of a personal value tells nothing about it.
      def basis(key)
        row = Setting.uncached { Setting.where(key: key).pick(:value, :updated_at) }
        digest([ "setting", key, row&.first, row&.last&.utc&.iso8601(6) ])
      end

      def digest(parts) = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, parts.to_json)

      # The value in effect, as the reader gives it; for a setting read
      # before Rails exists, what the next start would read (this process
      # keeps what it started with).
      def reading(definition)
        if BootSettings::DEFINITIONS.key?(definition.key)
          FeedSettings.raw(definition.key).to_s.strip.presence
        else
          reader = definition.reader
          reader.respond_to?(:call) ? reader.call : FeedSettings.public_send(reader)
        end
      end

      # A reading as the text the page would save; nil for none.
      def text_of(definition, value)
        case value
        when nil then definition.key == "AI_FALLBACK_MODEL" ? "none" : nil
        when Array then value.empty? ? nil : value.join(", ")
        when BigDecimal, Float then Types.format_number(value)
        when ActiveSupport::TimeZone then value.tzinfo.name
        when Date then value.iso8601
        else value.to_s.presence
        end
      end

      # The value in effect as text (nil for none), and where it comes from.
      def in_effect(definition) = text_of(definition, reading(definition))

      def source_of(key) = { page: "page", page_invalid: "default", heroku: "heroku", default: "default" }.fetch(FeedSettings.source(key))
    end

    # by: the AdminUser of the session, or for `bin/rails settings:clear` the
    # name the operator gave (BY). hosts: every host the request came in
    # under (the Host header and a forwarded host), each of which APP_HOST
    # must keep. password: what the owner typed on the confirmation page,
    # for an owner switch; checked once per Save, kept in memory only and
    # never shown (#inspect).
    def initialize(by:, hosts: nil, password: nil)
      @by = by
      @hosts = Array(hosts).filter_map { |host| host.to_s.downcase.sub(/:\d+\z/, "").presence }.uniq
      @password = password
    end

    def inspect = "#<#{self.class.name} by=#{@by.is_a?(AdminUser) ? "admin #{@by.id}" : 'task'}>"
    alias_method :to_s, :inspect

    # Saves a value.
    def save(key, input, basis: nil, domain: nil)
      write(:saved, key, input, basis: basis, domain: domain)
    end

    # Removes the saved value: Heroku's value, else the default, holds again.
    def clear(key, basis: nil, domain: nil)
      write(:cleared, key, nil, basis: basis, domain: domain)
    end

    # Copies the value in effect, as the page would save it, from Heroku to
    # the page; refused where that would change what is in effect.
    def take_over(key, domain: nil)
      write(:taken_over, key, nil, basis: nil, domain: domain)
    end

    # Whether the owner gave the right password: checked once, the first
    # time an owner switch needs it, and then known. :ok, :wrong or :locked.
    def reauth
      @reauth ||= Reauth.check(@by, @password)
    end

    # What a save or a clearing would refuse, without the lock and without a
    # write, apart from the basis and the domain the page itself carries:
    # for the confirmation page, which says it and offers no button.
    def check(key, input, clear: false, take_over: false)
      action = clear ? :cleared : (take_over ? :taken_over : :saved)
      Store.fresh { decide(action, key, input, basis: nil, domain: nil, checking: true) }.first
    end

    # The value a save would leave in effect (as text) and what a value of an
    # owner switch would do, for the confirmation page.
    def proposed(key, input, clear: false)
      definition = Registry[key]
      value = clear ? nil : Types.cast(definition, input).value
      Store.fresh { Store.as_if(key => value) { self.class.in_effect(definition) } }
    end

    private

    def write(action, key, input, basis:, domain:)
      # Before the lock and the transaction: a wrong password is counted
      # whatever else happens, and a refused one checks nothing further.
      return refused(key, Reauth.message(reauth)).first if password_needed?(key) && reauth != :ok

      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK})")
        Store.fresh do
          result, plan = decide(action, key, input, basis: basis, domain: domain, checking: false)
          result = apply(action, key, plan) if result.ok? && plan
        end
      end
      log(result) if result.changed?
      result
    rescue Changed
      Result.new(key: key.to_s, errors: [ "#{key} stays in Heroku: a copy would change what is in effect; save a value yourself" ], change: nil)
    end

    # [a Result, and what to write (nil: nothing)].
    def decide(action, key, input, basis:, domain:, checking:)
      definition = Registry[key.to_s]
      return refused(key, "#{key} is not a setting the page takes") unless definition&.movable?

      errors = who_errors(definition, action, checking: checking)
      return refused(key, *errors) if errors.any?

      value, errors = value_for(action, definition, input)
      return refused(key, *errors) if errors.any?

      errors = [ *basis_errors(definition, basis, checking || action == :taken_over), *domain_errors(definition, domain, checking), *guard_errors(definition, value) ]
      return refused(key, *errors) if errors.any?

      row = Setting.find_by(key: definition.key)
      return [ Result.new(key: definition.key, errors: [], change: nil), nil ] if unchanged?(action, row, value)

      [ Result.new(key: definition.key, errors: [], change: nil), { definition: definition, value: value, row: row } ]
    end

    # --- who ------------------------------------------------------------------------

    # An owner switch, saved by an administrator who is an owner now: the
    # password is asked. Anyone else is refused in who_errors without one.
    def password_needed?(key)
      definition = Registry[key.to_s]
      definition&.movable? && definition.owner? && @by.is_a?(AdminUser) && AdminUser.where(id: @by.id, owner: true).exists?
    end

    # checking: the confirmation page asks what would be refused, before the
    # password is typed.
    def who_errors(definition, action, checking:)
      return (action == :cleared ? [] : [ "A value is saved on the settings page only; the task clears." ]) unless @by.is_a?(AdminUser)

      admin = checking ? AdminUser.find_by(id: @by.id) : AdminUser.lock.find_by(id: @by.id)
      return [ "The administrator no longer exists." ] if admin.nil?
      return [ OWNER_ONLY ] if definition.owner? && !(admin.owner? && (checking || @reauth == :ok))
      return [ "#{definition.key} #{PRODUCTION_ONLY}" ] if definition.production_only && action != :cleared && !production?

      []
    end

    # Production, or the specs against the stand-ins (AGENTS.md).
    def production? = Rails.env.production? || Rails.env.test?

    def changed_by = @by.is_a?(AdminUser) ? @by.email : @by.to_s.squish.truncate(100)

    # --- the value -------------------------------------------------------------------

    # [the canonical text to save (nil: none), errors].
    def value_for(action, definition, input)
      case action
      when :cleared then [ nil, [] ]
      when :taken_over then taken_over_value(definition)
      else
        result = Types.cast(definition, input)
        return [ nil, result.errors.map { |reason| "#{definition.key} #{reason}" } ] unless result.ok?

        [ result.value, price_errors(definition, result.value) ]
      end
    end

    # Heroku's value as the app reads it today, as the page would save it.
    def taken_over_value(definition)
      return [ nil, [ "#{definition.key} has a value saved on the page already" ] ] unless Store.value(definition.key).nil?
      return [ nil, [ "#{definition.key} has no value in Heroku" ] ] if FeedSettings.heroku(definition.key).to_s.strip.empty?

      text = self.class.in_effect(definition)
      return [ nil, [ "#{definition.key} stays in Heroku: Heroku's value is read as no value; save one yourself" ] ] if text.nil?

      result = Types.cast(definition, text)
      return [ nil, [ "#{definition.key} stays in Heroku: the page would not accept its value (#{result.errors.join('; ')}); save one yourself" ] ] unless result.ok?

      [ result.value, price_errors(definition, result.value) ]
    end

    # A model needs a price for today (config/ai_model_prices.yml).
    def price_errors(definition, value)
      return [] unless %i[model fallback_model].include?(definition.type) && value != "none"
      return [] if Ai::PriceList.price_for(Ai::PROVIDER, value, on: FeedSettings.business_day)

      [ "#{definition.key} names a model without a price for today in config/ai_model_prices.yml" ]
    end

    # --- what the page was shown with --------------------------------------------------

    # An owner switch is confirmed on a page that carried the row's digest.
    # The takeover checks the digest of its whole list (FeedSettings::Takeover).
    def basis_errors(definition, basis, skip)
      return [] if skip
      return [] if basis.nil? && !(definition.owner? && @by.is_a?(AdminUser))

      ActiveSupport::SecurityUtils.secure_compare(basis.to_s, self.class.basis(definition.key)) ? [] : [ STALE ]
    end

    # A switch that names the shop is confirmed for the configured domain.
    def domain_errors(definition, domain, checking)
      return [] if checking || !(definition.shop && definition.owner? && @by.is_a?(AdminUser))

      domain.to_s.strip.downcase == FeedSettings.shopify_shop_domain.to_s ? [] : [ OTHER_SHOP ]
    end

    # --- the guards, on what would be in effect afterwards -------------------------------

    def guard_errors(definition, value)
      key = definition.key
      domain_before = FeedSettings.shopify_shop_domain
      Store.as_if(key => value) do
        [ *app_host_errors(key), *shop_domain_errors(key, domain_before), *automation_shop_errors(key, value), *pair_errors(key) ]
      end
    end

    # The page the owner is on stays reachable: the list keeps every host
    # the request came in under, the Host header and a forwarded host alike,
    # as Rails' host check asks for both (or none: every host). The task has
    # no request.
    def app_host_errors(key)
      return [] unless key == "APP_HOST" && @by.is_a?(AdminUser)
      return [ "APP_HOST cannot be changed without the host of the request" ] if @hosts.empty?

      hosts = Hosts.list
      return [] if hosts.nil?

      permissions = ActionDispatch::HostAuthorization::Permissions.new(hosts)
      missing = @hosts.reject { |host| hosts.any? && permissions.allows?(host) }
      return [] if missing.empty?

      [ "APP_HOST must keep #{missing.join(' and ')}, the #{missing.size == 1 ? 'host' : 'hosts'} this page came in under: " \
        "without it the settings page could not be reached" ]
    end

    # Another shop is a migration once the app holds a product of the shop
    # or wrote to it: the domain in effect after a save or a clearing,
    # Heroku's value included, must be the one the app wrote to, and "none"
    # is refused too. Before that, the first value and every other pass. A
    # franchise's entry the app created there, or may have (#115), is such
    # a write, as a pushed product is.
    def shop_domain_errors(key, before)
      return [] unless key == "SHOPIFY_SHOP_DOMAIN"
      return [] unless ShopProduct.exists? || ShopPush.where(dry_run: false).exists? || FranchisePush.written.exists?

      written = written_domain || before
      after = FeedSettings.shopify_shop_domain
      return [] if written.nil? || after == written

      [ MIGRATION ]
    end

    # The shop the app wrote to: the newest domain a write named (a confirmed
    # push, a scheduled draft or activation, a franchise's entry) or that was in effect at a change of the
    # setting (its value afterwards, else before), whichever is newest. A
    # clearing in between ("none") does not reset it: the next save of
    # another domain is still a move.
    def written_domain
      change = SettingChange.where(key: "SHOPIFY_SHOP_DOMAIN").order(created_at: :desc, id: :desc)
                            .pluck(:created_at, :new_value, :old_value).find { |_, after, before| after || before }
      records = [
        ShopPushRequest.where(dry_run: false).where.not(shop_domain: nil).order(created_at: :desc).pick(:created_at, :shop_domain),
        ScheduledDraft.order(started_at: :desc).pick(:started_at, :shop_domain),
        ScheduledActivation.order(started_at: :desc).pick(:started_at, :shop_domain),
        FranchisePush.written.order(finished_at: :desc).pick(:finished_at, :shop_domain),
        ([ change[0], change[1] || change[2] ] if change)
      ].compact
      records.max_by(&:first)&.last&.downcase
    end

    # The shop of the drafts is chosen, not typed: the configured domain.
    def automation_shop_errors(key, value)
      return [] unless key == "IMPORT_AUTOMATION_SHOP" && value
      return [] if FeedSettings.shopify_shop_domain.present? && value == FeedSettings.shopify_shop_domain

      [ "IMPORT_AUTOMATION_SHOP must be the configured shop's domain (SHOPIFY_SHOP_DOMAIN): it is chosen, not typed" ]
    end

    # The pairs that must agree, where one of them is saved.
    def pair_errors(key)
      errors = []
      if %w[HTTP_MAX_BACKOFF HTTP_RETRY_BASE_DELAY].include?(key) && FeedSettings.http_max_backoff < FeedSettings.http_retry_base_delay
        errors << "HTTP_MAX_BACKOFF must not be below HTTP_RETRY_BASE_DELAY"
      end
      if %w[API_PAGE_SIZE_DEFAULT API_PAGE_SIZE_MAX].include?(key) && FeedSettings.api_page_size_default > FeedSettings.api_page_size_max
        errors << "API_PAGE_SIZE_DEFAULT must not be above API_PAGE_SIZE_MAX"
      end
      errors << "DB_POOL must be at least RAILS_MAX_THREADS + JOB_THREADS + 2" if %w[DB_POOL RAILS_MAX_THREADS JOB_THREADS].include?(key) && pool_too_small?
      errors
    end

    def pool_too_small?
      pool = FeedSettings.raw("DB_POOL").to_s.strip
      return false unless pool.match?(/\A\d+\z/)

      threads = FeedSettings.integer("RAILS_MAX_THREADS", 3)
      jobs = FeedSettings.integer("JOB_THREADS", 3)
      pool.to_i < threads + jobs + 2
    end

    # --- the write -------------------------------------------------------------------------

    def unchanged?(action, row, value)
      case action
      when :cleared then row.nil?
      when :saved then row&.value == value
      else false
      end
    end

    def apply(action, key, plan)
      definition = plan.fetch(:definition)
      value = plan.fetch(:value)
      before = self.class.reading(definition)
      before_text = self.class.text_of(definition, before)
      source_before = self.class.source_of(key)

      writing do
        row = plan.fetch(:row)
        if value.nil? then row&.destroy!
        else (row || Setting.new(key: key)).update!(value: value, saved_by: changed_by)
        end

        after = self.class.reading(definition)
        raise Changed if action == :taken_over && self.class.text_of(definition, after) != before_text

        kept = !definition.personal?
        change = SettingChange.create!(
          key: key, action: action.to_s, old_value: (before_text if kept), new_value: (self.class.text_of(definition, after) if kept),
          source_before: source_before, source_after: self.class.source_of(key), owner_switch: definition.owner?, values_kept: kept,
          changed_by: changed_by, note: note(action), created_at: Time.current
        )
        Result.new(key: key, errors: [], change: change)
      end
    end

    def note(action)
      case action
      when :taken_over then "Taken over from Heroku."
      when :cleared then ("bin/rails settings:clear" unless @by.is_a?(AdminUser))
      end
    end

    def writing
      previous = ActiveSupport::IsolatedExecutionState[:feed_settings_save]
      ActiveSupport::IsolatedExecutionState[:feed_settings_save] = true
      yield
    ensure
      ActiveSupport::IsolatedExecutionState[:feed_settings_save] = previous
    end

    # One event: the key, the action, who (an administrator's ID, never an
    # address), whether it is an owner switch, and the values only where they
    # are not personal.
    def log(result)
      change = result.change
      EventLog.info(
        "settings.changed",
        key: change.key, action: change.action, admin: (@by.id if @by.is_a?(AdminUser)), task: ("settings:clear" unless @by.is_a?(AdminUser)),
        owner_switch: change.owner_switch, old_value: change.old_value, new_value: change.new_value,
        source_before: change.source_before, source_after: change.source_after
      )
    end

    def refused(key, *errors) = [ Result.new(key: key.to_s, errors: errors, change: nil), nil ]
  end
end
