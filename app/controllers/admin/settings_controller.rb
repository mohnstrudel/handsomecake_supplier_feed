module Admin
  # The settings page (#76; docs/ENVIRONMENT.md): every setting of
  # FeedSettings::Registry with its description, the value in effect, where
  # it comes from (the page, Heroku or the default), its default and what
  # the page accepts, and the forms that change a value.
  #
  # Every value is written by FeedSettings::Save, which checks everything
  # again. A setting that is not an owner switch is saved or cleared with
  # one request. An owner switch is shown on a confirmation page of its own
  # (a GET that changes nothing), and written by that page's POST, which
  # needs the signed-in owner's password (owner, 2026-12-15): a wrong one
  # saves nothing and is logged with the administrator's ID alone, and the
  # attempts are limited per administrator and address. An administrator
  # who is not marked as owner sees the owner switches without a form.
  #
  # A secret is "set" or "not set", never a value; so is a personal value,
  # which a person types anew to change it. The development-only variables
  # are listed in docs/ENVIRONMENT.md alone.
  class SettingsController < BaseController
    # The confirming POSTs that take the password.
    rate_limit to: 5, within: 15.minutes, only: %i[commit take_over], by: -> { "#{current_admin&.id}:#{request.remote_ip}" },
               with: -> { redirect_to admin_settings_path, alert: "Too many attempts. Try again in a few minutes.", status: :see_other }

    NOT_OWNER = "Only an administrator marked as owner changes an owner switch (bin/rails admin:owner, on the app).".freeze
    WRONG_PASSWORD = "The password is not right. Nothing was saved.".freeze

    before_action :load_definition, only: %i[show update destroy confirm commit]

    def index
      @query = text_param(:q)
      entries = FeedSettings::Registry.all.reject { |definition| definition.stays == :development }
                                    .map { |definition| FeedSettings::Entry.for(definition) }
      @invalid = entries.select(&:invalid?)
      @refused = entries.select(&:heroku_refused?)
      @waiting = entries.select(&:waits_for_restart?)
      @overridden = entries.select { |entry| entry.movable? && entry.saved? && entry.heroku_set }
      @takeover = current_admin.owner? ? FeedSettings::Takeover.new(by: current_admin).candidates.count(&:ready?) : 0
      @groups = FeedSettings::Registry.grouped(entries.select { |entry| entry.matches?(@query) }.map(&:definition)).map do |group, title, definitions|
        [ group, title, definitions.map { |definition| entries.find { |entry| entry.definition == definition } } ]
      end
      @count = @groups.sum { |_, _, members| members.size }
      @boot_state = BootSettings.state
      @owner_changes = FeedSettings::History.owner_switches(limit: 10)
      @owners = AdminUser.where(owner: true).count
    end

    def show
      @entry = FeedSettings::Entry.for(@definition)
      @boot_state = BootSettings.state
      @history = paginate(FeedSettings::History.of(@definition.key), per_page: 20)
    end

    # A setting that is not an owner switch: saved at once. An owner switch
    # goes to its confirmation page, and nothing is saved here.
    def update
      return to_confirmation(value: value_param) if @definition.owner?

      result = saver.save(@definition.key, value_param, basis: text_param(:basis))
      result.ok? ? done(result) : refused_here(result)
    end

    def destroy
      return to_confirmation(clear: "1") if @definition.owner?

      result = saver.clear(@definition.key, basis: text_param(:basis))
      result.ok? ? done(result) : refused_here(result)
    end

    # The confirmation page of an owner switch: names the change and
    # changes nothing.
    def confirm
      return redirect_to(admin_setting_path(@definition.key), alert: "#{@definition.key} needs no confirmation.") unless @definition.owner?
      return redirect_to(admin_setting_path(@definition.key), alert: NOT_OWNER) unless current_admin.owner?

      @proposal = proposal
    end

    # The confirmed change of an owner switch: the owner, the password, then
    # FeedSettings::Save checks the owner, the value, the basis and the
    # domain again.
    def commit
      return redirect_to(admin_setting_path(@definition.key), alert: NOT_OWNER, status: :see_other) unless @definition.owner? && current_admin.owner?
      return wrong_password { @proposal = proposal } unless password?

      options = { basis: text_param(:basis), domain: params[:shop].to_s, confirmed: true }
      result = clearing? ? saver.clear(@definition.key, **options) : saver.save(@definition.key, value_param, **options)
      return done(result) if result.ok?

      @proposal = proposal
      @refusal = result.errors
      render :confirm, status: :unprocessable_content
    end

    # What the takeover would copy, or why not. Owners only (the plan of #76, section 10).
    def takeover
      return redirect_to(admin_settings_path, alert: NOT_OWNER, status: :see_other) unless current_admin.owner?

      load_takeover
    end

    # The owner switches among it need the password; a takeover without one copies nothing.
    def take_over
      return redirect_to(admin_settings_path, alert: NOT_OWNER, status: :see_other) unless current_admin.owner?

      owners = pending_owner_switches?
      return wrong_password { load_takeover } if owners && !password?

      outcome = takeover_service.call(basis: text_param(:basis), owners: owners, domain: params[:shop].to_s)
      if outcome.stale?
        return redirect_to(takeover_admin_settings_path, alert: "The values changed since the page was shown: look at it again. Nothing was copied.", status: :see_other)
      end

      message = outcome.copied.any? ? "Taken over from Heroku: #{outcome.copied.join(', ')}. No value in effect changed." : "Nothing was taken over."
      message += " Stays in Heroku: #{outcome.skipped.map(&:first).join(', ')}." if outcome.skipped.any?
      redirect_to admin_settings_path(anchor: "takeover"), notice: message, status: :see_other
    end

    private

    def load_definition
      @definition = FeedSettings::Registry[params[:key]]
      raise ActiveRecord::RecordNotFound, "No such setting" if @definition.nil? || @definition.stays == :development
    end

    def saver = FeedSettings::Save.new(by: current_admin, host: request.host)
    def takeover_service = FeedSettings::Takeover.new(by: current_admin, host: request.host)

    # The value as typed: a String, or nothing.
    def value_param = params[:value].is_a?(String) ? params[:value] : nil
    def clearing? = params[:clear] == "1"

    def password?
      password = params[:password]
      password.is_a?(String) && password.present? && current_admin.authenticate(password).present?
    end

    # Nothing is saved; the page is shown again with a message, and the
    # attempt is logged with the administrator's ID alone.
    def wrong_password
      EventLog.warn("settings.reauth_failed", admin: current_admin.id)
      yield
      flash.now[:alert] = WRONG_PASSWORD
      render(action_name == "take_over" ? :takeover : :confirm, status: :unprocessable_content)
    end

    def proposal = FeedSettings::Proposal.for(@definition, input: value_param, clear: clearing?, save: saver)

    def to_confirmation(**query)
      return redirect_to(admin_setting_path(@definition.key), alert: NOT_OWNER, status: :see_other) unless current_admin.owner?

      redirect_to confirm_admin_setting_path(@definition.key, **query), status: :see_other
    end

    def done(result)
      redirect_to admin_setting_path(@definition.key), notice: notice_for(result), status: :see_other
    end

    def notice_for(result)
      return "Nothing changed." unless result.changed?

      change = result.change
      verb = { "saved" => "Saved", "cleared" => "Cleared" }.fetch(change.action, "Taken over")
      return "#{verb}: #{change.key}." unless change.values_kept

      "#{verb}: #{change.key} is #{change.new_value || 'none'} now (from #{change.source_after})."
    end

    def refused_here(result)
      @entry = FeedSettings::Entry.for(@definition)
      @boot_state = BootSettings.state
      @history = paginate(FeedSettings::History.of(@definition.key), per_page: 20)
      @refusal = result.errors
      @typed = value_param unless @definition.personal?
      render :show, status: :unprocessable_content
    end

    def load_takeover
      @candidates = takeover_service.candidates
      @basis = takeover_service.basis(@candidates)
      @domain = FeedSettings.shopify_shop_domain
    end

    def pending_owner_switches? = takeover_service.candidates.any? { |candidate| candidate.ready? && candidate.owner? }
  end
end
