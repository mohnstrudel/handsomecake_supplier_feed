require "rails_helper"

# Saving on the settings page (#76, part 2): a setting that is not an owner
# switch is saved with one request; an owner switch only by an
# administrator marked as owner, on its confirmation page, by that page's
# POST with the password (owner, 2026-12-15); the takeover from Heroku; and
# nothing of a password or a personal value in a log.
RSpec.describe "Admin settings: saving", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:password) { AdminHelpers::ADMIN_PASSWORD }
  let(:host) { "www.example.com" }

  def page = Nokogiri::HTML(response.body)
  def text = page.text.squish

  def owner! = sign_in_admin(create_owner(email: "owner@example.com", password: password))
  def helper! = sign_in_admin(create(:admin_user, email: "helper@example.com", password: password))

  def state = [ Setting.order(:id).map(&:attributes), SettingChange.order(:id).map(&:attributes), AdminUser.where(owner: true).count ]

  # The confirming POST as the confirmation page sends it.
  def confirm(key, value: nil, clear: false, password: self.password, basis: FeedSettings::Save.basis(key), shop: FeedSettings.shopify_shop_domain.to_s)
    params = { basis: basis, shop: shop, password: password }
    params.merge!(clear ? { clear: "1" } : { value: value })
    post "/admin/settings/#{key}/confirm", params: params.compact
  end

  def capture_log(level: :info)
    log = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log, level: level))
    allow(Rails).to receive(:logger).and_return(logger)
    allow(ActionController::Base).to receive(:logger).and_return(logger)
    allow(ActiveRecord::Base).to receive(:logger).and_return(logger)
    log
  end

  def events(log) = log.string.scan(/\{"event".*\}/).map { |line| JSON.parse(line) }

  describe "a setting that is not an owner switch" do
    before { helper! }

    it "is saved with one request, which redirects to the setting's page and says what holds now" do
      patch "/admin/settings/SYNC_MAX_PAGES", params: { value: "12", basis: FeedSettings::Save.basis("SYNC_MAX_PAGES") }

      expect(response).to redirect_to("/admin/settings/SYNC_MAX_PAGES")
      expect(response).to have_http_status(:see_other)
      expect(flash[:notice]).to eq("Saved: SYNC_MAX_PAGES is 12 now (from page).")
      expect(FeedSettings.sync_max_pages).to eq(12)
      expect(SettingChange.sole).to have_attributes(changed_by: "helper@example.com", owner_switch: false)

      follow_redirect!
      expect(page.at_css("#history").text).to include("saved", "10", "12", "helper@example.com")
    end

    it "is refused outside what the page accepts: the page again with the reason, and nothing saved" do
      patch "/admin/settings/SYNC_MAX_PAGES", params: { value: "31" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#refusal").text).to include("SYNC_MAX_PAGES is not between 1 and 30")
      expect(page.at_css("#setting-value")["value"]).to eq("31")
      expect(Setting.count + SettingChange.count).to eq(0)
    end

    it "is cleared, so that Heroku's value holds again" do
      FeedSettings::Save.new(by: AdminUser.last).save("SYNC_MAX_PAGES", "12")

      with_environment("SYNC_MAX_PAGES" => "7") do
        delete "/admin/settings/SYNC_MAX_PAGES", params: { basis: FeedSettings::Save.basis("SYNC_MAX_PAGES") }

        expect(flash[:notice]).to eq("Cleared: SYNC_MAX_PAGES is 7 now (from heroku).")
        expect(FeedSettings.sync_max_pages).to eq(7)
      end
    end

    it "refuses a form shown before another save" do
      stale = FeedSettings::Save.basis("SYNC_MAX_PAGES")
      FeedSettings::Save.new(by: AdminUser.last).save("SYNC_MAX_PAGES", "12")

      patch "/admin/settings/SYNC_MAX_PAGES", params: { value: "13", basis: stale }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#refusal").text).to include(FeedSettings::Save::STALE)
      expect(FeedSettings.sync_max_pages).to eq(12)
    end

    it "keeps a personal value off the page: the form is empty, and a refusal does not echo it" do
      FeedSettings::Save.new(by: AdminUser.last).save("REPORT_TO", "someone@example.com")

      get "/admin/settings/REPORT_TO"
      expect(page.at_css("#setting-value")["value"]).to be_nil
      patch "/admin/settings/REPORT_TO", params: { value: "other@example.com, not-an-address" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include("someone@example.com", "other@example.com", "not-an-address")
      patch "/admin/settings/REPORT_TO", params: { value: "other@example.com" }
      expect(flash[:notice]).to eq("Saved: REPORT_TO.")
    end
  end

  describe "an owner switch, for an administrator who is not an owner" do
    before { helper! }

    it "is shown read-only, with no form" do
      get "/admin/settings/IMPORT_AUTOMATION"

      expect(page.at_css("#read-only").text).to include("only an administrator marked as owner changes it")
      expect(page.at_css("#change-form")).to be_nil
      expect(page.at_css("#clear-form")).to be_nil
    end

    it "cannot be changed by any route, a crafted POST with the right password included" do
      before = state
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        patch "/admin/settings/IMPORT_AUTOMATION", params: { value: "drafts" }
        expect(response).to redirect_to("/admin/settings/IMPORT_AUTOMATION")
        put "/admin/settings/IMPORT_AUTOMATION", params: { value: "drafts" }
        delete "/admin/settings/IMPORT_AUTOMATION"
        get "/admin/settings/IMPORT_AUTOMATION/confirm", params: { value: "drafts" }
        expect(response).to redirect_to("/admin/settings/IMPORT_AUTOMATION")
        expect(flash[:alert]).to eq(Admin::SettingsController::NOT_OWNER)
        confirm("IMPORT_AUTOMATION", value: "drafts")
        expect(response).to redirect_to("/admin/settings/IMPORT_AUTOMATION")
        confirm("IMPORT_AUTOMATION", clear: true)
        post "/admin/settings/takeover", params: { basis: "x", password: password }
      end

      expect(state).to eq(before)
      expect(FeedSettings.import_automation_stage).to eq("off")
    end
  end

  describe "an owner switch, for an owner" do
    before { owner! }

    # The review of #111, step 5: what the owner has to heed stands on the password page, unfolded.
    it "says on the password page what the setting means, with the advice for the first live run" do
      { "IMPORT_AUTOMATION_SINCE" => [ "2026-12-10", "Products already in the import are still prepared, whatever their date." ],
        "IMPORT_AUTOMATION_STOCK_PER_DAY" => [ "5", "the limit per run holds for it too. Set it to 1 for the first live day." ] }.each do |key, (value, words)|
        get "/admin/settings/#{key}/confirm", params: { value: value }

        shown = Nokogiri::HTML(response.body).at_css("#proposal")
        shown.css("details").each(&:remove)
        expect(shown.text.squish).to include(words)
      end
    end

    it "goes from its form to the confirmation page, which saves nothing" do
      patch "/admin/settings/IMPORT_AI_ENABLED", params: { value: "true" }

      expect(response).to redirect_to("/admin/settings/IMPORT_AI_ENABLED/confirm?value=true")
      expect(Setting.count).to eq(0)
      delete "/admin/settings/IMPORT_AI_ENABLED"
      expect(response).to redirect_to("/admin/settings/IMPORT_AI_ENABLED/confirm?clear=1")
    end

    it "names the change on the confirmation page: the value in effect, the new one, what it does and the shop" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com", "IMPORT_AUTOMATION" => "dry_run") do
        before = state
        get "/admin/settings/IMPORT_AUTOMATION/confirm", params: { value: "drafts" }

        expect(response).to have_http_status(:ok)
        expect(page.at_css("#proposal").text.squish).to include("In effect now dry_run from Heroku", "drafts, saved on this page")
        expect(page.at_css("#effect").text).to include("creates the new products nothing stands in the way of as drafts")
        expect(page.at_css("#shop").text).to eq("test-shop.myshopify.com")
        form = page.at_css("#confirm-form")
        expect(form["method"]).to eq("post")
        expect(form.at_css("input[name='shop']")["value"]).to eq("test-shop.myshopify.com")
        expect(form.at_css("input[name='basis']")["value"]).to eq(FeedSettings::Save.basis("IMPORT_AUTOMATION"))
        expect(form.at_css("input[name='password'][type='password']")["value"]).to be_nil
        expect(state).to eq(before)
      end
    end

    it "lists the hosts a list adds and takes out, and the connected apps that lose their redirect host" do
      create(:oauth_application)

      get "/admin/settings/OAUTH_REDIRECT_HOSTS/confirm", params: { value: "claude.ai" }

      entries = page.at_css("#entries").text.squish
      expect(entries).to include("added: claude.ai: an app an administrator registers may then send authorization codes to https://claude.ai/…")
      expect(entries).to include("removed: chatgpt.com", "1 connected app redirect to a host that is removed")
    end

    it "says on the confirmation page what would be refused, and offers no button" do
      get "/admin/settings/IMPORT_AUTOMATION_DRAFTS_PER_RUN/confirm", params: { value: "21" }

      expect(page.at_css("#refusal").text).to include("IMPORT_AUTOMATION_DRAFTS_PER_RUN is not between 1 and 20")
      expect(page.at_css("#confirm-form")).to be_nil
    end

    it "is saved by the confirming POST with the password, which redirects" do
      log = capture_log
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        confirm("SHOPIFY_ADMIN_PUSH_ENABLED", value: "true")

        expect(response).to redirect_to("/admin/settings/SHOPIFY_ADMIN_PUSH_ENABLED")
        expect(response).to have_http_status(:see_other)
        expect(FeedSettings.shopify_admin_push_enabled?).to be(true)
      end
      expect(SettingChange.sole).to have_attributes(owner_switch: true, changed_by: "owner@example.com", new_value: "true")
      expect(events(log).map { |event| event["event"] }).to include("settings.changed")
      expect(enqueued_jobs).to be_empty
    end

    # The fourth stage (owner, 2026-12-17, #29): an owner's value like the
    # others, saved with the password, on a page that says customers see
    # what it activates and names the shop; its numbers within their bounds.
    it "saves the stage activate only by the confirming POST with the password, on a page that names the shop and what customers see" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com", "IMPORT_AUTOMATION" => "drafts") do
        get "/admin/settings/IMPORT_AUTOMATION/confirm", params: { value: "activate" }
        expect(page.at_css("#effect").text).to include("activates the drafts it created itself", "customers see them", "set the stage back to drafts before rolling back")
        expect(page.at_css("#shop").text).to eq("test-shop.myshopify.com")

        confirm("IMPORT_AUTOMATION", value: "activate", password: "wrong-horse-battery-staple")
        expect(FeedSettings.import_automation_stage).to eq("drafts")

        confirm("IMPORT_AUTOMATION", value: "activate")
        expect(response).to redirect_to("/admin/settings/IMPORT_AUTOMATION")
        expect(FeedSettings.import_automation_activates?).to be(true)

        get "/admin/settings/IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS/confirm", params: { value: "0" }
        expect(page.at_css("#refusal").text).to include("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS is not between 1 and 336")
        get "/admin/settings/IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN/confirm", params: { value: "21" }
        expect(page.at_css("#refusal").text).to include("IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN is not between 1 and 20")
        confirm("IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY", value: "1")
        expect(FeedSettings.import_automation_activations_per_day).to eq(1)
      end
      expect(SettingChange.order(:id).pluck(:key, :new_value, :owner_switch)).to eq([ [ "IMPORT_AUTOMATION", "activate", true ], [ "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY", "1", true ] ])
      expect(enqueued_jobs).to be_empty
    end

    it "clears by the confirming POST" do
      confirm("IMPORT_AI_ENABLED", value: "true")
      confirm("IMPORT_AI_ENABLED", clear: true)

      expect(flash[:notice]).to eq("Cleared: IMPORT_AI_ENABLED is false now (from default).")
      expect(Setting.count).to eq(0)
    end

    it "saves nothing with a wrong or missing password, shows the page again, and logs the attempt with the ID alone" do
      log = capture_log
      before = state

      confirm("IMPORT_AI_ENABLED", value: "true", password: "wrong-horse-battery-staple")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("[role='alert']").text).to include("The password is not right. Nothing was saved.")
      expect(page.at_css("input[name='password']")["value"]).to be_nil
      expect(response.body).not_to include("wrong-horse-battery-staple")
      confirm("IMPORT_AI_ENABLED", value: "true", password: nil)
      expect(response).to have_http_status(:unprocessable_content)

      expect(state).to eq(before)
      failed = events(log).select { |event| event["event"] == "settings.reauth_failed" }
      expect(failed).to eq([ { "event" => "settings.reauth_failed", "admin" => AdminUser.find_by(email: "owner@example.com").id } ] * 2)
      expect(log.string).not_to include("wrong-horse-battery-staple", "owner@example.com")
    end

    it "checks everything again: a basis that went stale and a shop's domain that changed are refused" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        stale = FeedSettings::Save.basis("IMPORT_AUTOMATION_DRAFTS_PER_RUN")
        confirm("IMPORT_AUTOMATION_DRAFTS_PER_RUN", value: "1")

        confirm("IMPORT_AUTOMATION_DRAFTS_PER_RUN", value: "2", basis: stale)
        expect(response).to have_http_status(:unprocessable_content)
        expect(page.at_css("#refusal").text).to include(FeedSettings::Save::STALE)

        confirm("IMPORT_AUTOMATION_DRAFTS_PER_RUN", value: "2", shop: "other-shop.myshopify.com")
        expect(page.at_css("#refusal").text).to include(FeedSettings::Save::OTHER_SHOP)
        expect(FeedSettings.import_automation_drafts_per_run).to eq(1)
      end
    end

    it "is refused where the owner's mark was taken away after the page was shown" do
      get "/admin/settings/IMPORT_AI_ENABLED/confirm", params: { value: "true" }
      AdminUser.update_all(owner: false)

      confirm("IMPORT_AI_ENABLED", value: "true")

      expect(response).to redirect_to("/admin/settings/IMPORT_AI_ENABLED")
      expect(Setting.count).to eq(0)
    end

    it "keeps the host this page came in on in APP_HOST" do
      confirm("APP_HOST", value: "feed.example.com")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#refusal").text).to include("APP_HOST must keep #{host}")

      confirm("APP_HOST", value: "feed.example.com, #{host}")
      expect(FeedSettings.app_hosts).to eq([ "feed.example.com", host ])
    end

    it "is never saved in a development environment where it is marked for production" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("development"))

      get "/admin/settings/IMPORT_JOIN_SUCCESSORS/confirm", params: { value: "true" }
      expect(page.at_css("#refusal").text).to include("IMPORT_JOIN_SUCCESSORS is saved in production only")
      expect(page.at_css("#confirm-form")).to be_nil

      confirm("IMPORT_JOIN_SUCCESSORS", value: "true")
      expect(response).to have_http_status(:unprocessable_content)
      expect(Setting.count).to eq(0)
    end
  end

  # Review of #76, fix 1: wrong passwords are counted in the database, per
  # administrator, and nothing else is: the real database, no cache.
  describe "the count of wrong passwords" do
    before { owner! }

    let(:owner) { AdminUser.find_by!(email: "owner@example.com") }

    def wrong(times) = times.times { confirm("IMPORT_AI_ENABLED", value: "true", password: "wrong-horse-battery-staple") }

    it "refuses the sixth attempt in 15 minutes after five wrong passwords, the right one included, without checking it" do
      log = capture_log
      wrong(5)
      expect(ReauthFailure.where(admin_user: owner).count).to eq(5)

      expect_any_instance_of(AdminUser).not_to receive(:authenticate)
      confirm("IMPORT_AI_ENABLED", value: "true")

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("[role='alert']").text).to include(FeedSettings::Reauth::LOCKED)
      expect(Setting.count).to eq(0)
      expect(ReauthFailure.count).to eq(5)
      locked = events(log).select { |event| event["event"] == "settings.reauth_locked" }
      expect(locked).to eq([ { "event" => "settings.reauth_locked", "admin" => owner.id } ])
    end

    it "lets ten correct saves in a row through, and does not reset the count with one" do
      wrong(4)
      10.times do |n|
        confirm("IMPORT_AUTOMATION_DRAFTS_PER_RUN", value: (n + 1).to_s)
        expect(response).to redirect_to("/admin/settings/IMPORT_AUTOMATION_DRAFTS_PER_RUN")
      end
      expect(FeedSettings.import_automation_drafts_per_run).to eq(10)
      expect(ReauthFailure.count).to eq(4)

      wrong(1)
      confirm("IMPORT_AI_ENABLED", value: "true")
      expect(page.at_css("[role='alert']").text).to include(FeedSettings::Reauth::LOCKED)
    end

    it "allows an attempt again once 15 minutes have passed" do
      wrong(5)
      travel(14.minutes, with_usec: true) do
        confirm("IMPORT_AI_ENABLED", value: "true")
        expect(page.at_css("[role='alert']").text).to include(FeedSettings::Reauth::LOCKED)
      end
      # with_usec: travel would otherwise truncate to the second, just short of 15 minutes.
      travel(15.minutes, with_usec: true) do
        confirm("IMPORT_AI_ENABLED", value: "true")
        expect(response).to redirect_to("/admin/settings/IMPORT_AI_ENABLED")
      end
      expect(FeedSettings.import_ai_enabled?).to be(true)
    end

    it "is one count for the confirmation page and the takeover, per administrator" do
      with_environment("IMPORT_AUTOMATION" => "dry_run") do
        get "/admin/settings/takeover"
        basis = page.at_css("input[name='basis']")["value"]
        3.times { post "/admin/settings/takeover", params: { basis: basis, password: "wrong-horse-battery-staple" } }
        wrong(2)

        post "/admin/settings/takeover", params: { basis: basis, password: password }
        expect(response).to have_http_status(:unprocessable_content)
        expect(page.at_css("[role='alert']").text).to include(FeedSettings::Reauth::LOCKED)
        expect(Setting.count).to eq(0)
      end

      other = create_owner(email: "other@example.com", password: password)
      sign_in_admin(other)
      confirm("IMPORT_AI_ENABLED", value: "true")
      expect(response).to redirect_to("/admin/settings/IMPORT_AI_ENABLED")
    end
  end

  # Review of #76, fix 2: a personal owner switch never travels in an
  # address and is never shown, on the way to the confirmation or back.
  describe "a personal owner switch" do
    before { owner! }

    def personal_owner_switches = %w[SCRAPER_CONTACT SCRAPER_USER_AGENT]

    def values = { "SCRAPER_CONTACT" => "contact-person@example.com", "SCRAPER_USER_AGENT" => "HandsomeCakeSupplierFeed/7.3 (markeragent)" }

    # The value, escaped, and its distinctive parts (not the domain or the app's name every page carries).
    def parts(value) = [ value, CGI.escape(value), *value.split(/[@ ()\/]/).reject { |part| part.size < 4 || %w[example.com HandsomeCakeSupplierFeed].include?(part) } ]

    before do
      allow(FeedSettings::Registry).to receive(:[]).and_wrap_original do |original, key|
        definition = original.call(key)
        key.to_s == "SCRAPER_USER_AGENT" ? definition.with(personal: true) : definition
      end
    end

    it "goes from its form to the confirmation by a POST, is not shown there, and is saved from a hidden field" do
      personal_owner_switches.each do |key|
        value = values.fetch(key)
        expect(FeedSettings::Registry[key]).to be_personal

        get "/admin/settings/#{key}"
        form = page.at_css("#change-form")
        expect(form["method"]).to eq("post")
        expect(form["action"]).to eq("/admin/settings/#{key}/review")
        expect(form["data-turbo"]).to eq("false")

        post "/admin/settings/#{key}/review", params: { value: value }
        expect(response).to have_http_status(:ok)
        expect(request.fullpath).to eq("/admin/settings/#{key}/review")
        expect(page.at_css("#new-value").text).to eq("a new value (not shown)")
        shown = page.dup.tap { |doc| doc.css("#confirm-form input[type='hidden']").each(&:remove) }.to_html
        expect(shown).not_to include(*parts(value))
        expect(page.at_css("#refusal")).to be_nil, -> { "#{key}: #{page.at_css("#refusal")&.text}" }
        expect(page.at_css("#confirm-form input[name='value']")["value"]).to eq(value)

        patch "/admin/settings/#{key}", params: { value: value }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Location"]).to be_nil
        expect(page.at_css("#new-value").text).to eq("a new value (not shown)")

        get "/admin/settings/#{key}/confirm", params: { value: value }
        expect(response).to redirect_to("/admin/settings/#{key}")
        expect(response.headers["Location"]).not_to include(*parts(value))
        expect(flash[:alert]).to eq(Admin::SettingsController::TYPE_AGAIN)

        confirm(key, value: value)
        expect(response).to have_http_status(:see_other)
        expect(response.headers["Location"]).to eq("http://#{host}/admin/settings/#{key}")
        expect(request.fullpath).to eq("/admin/settings/#{key}/confirm")
        expect(flash[:notice]).to eq("Saved: #{key}.")
        expect(Setting.find_by!(key: key).value).to eq(value)

        follow_redirect!
        expect(response.body).not_to include(*parts(value))
        confirm(key, value: "#{value}x", password: "wrong-horse-battery-staple")
        expect(response.body.sub(/<input[^>]*name="value"[^>]*>/, "")).not_to include(*parts(value))
      end
    end

    it "shows the canonical value a save would store for one that is not personal" do
      get "/admin/settings/IMPORT_AI_ENABLED/confirm", params: { value: "yes" }
      expect(page.at_css("#new-value").text).to eq("true")

      post "/admin/settings/IMPORT_AUTOMATION/review", params: { value: " Dry_Run " }
      expect(page.at_css("#new-value").text).to eq("dry_run")
    end
  end

  # Review of #76, fix 3: Rails' host check asks for the Host header and the
  # forwarded host alike, so APP_HOST keeps both.
  describe "APP_HOST behind a proxy" do
    before { owner! }

    it "refuses a list without the Host header the request came in with, and takes one with both" do
      headers = { "HTTP_HOST" => "internal.example.com:3000", "HTTP_X_FORWARDED_HOST" => "feed.example.com" }

      post "/admin/settings/APP_HOST/confirm", params: { value: "feed.example.com", basis: FeedSettings::Save.basis("APP_HOST"), password: password }, headers: headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#refusal").text).to include("APP_HOST must keep internal.example.com")
      expect(Setting.count).to eq(0)

      post "/admin/settings/APP_HOST/confirm", params: { value: "feed.example.com, internal.example.com", basis: FeedSettings::Save.basis("APP_HOST"), password: password },
                                              headers: headers
      expect(response).to have_http_status(:see_other)
      expect(FeedSettings.app_hosts).to eq(%w[feed.example.com internal.example.com])
    end
  end

  describe "the takeover" do
    let(:heroku) do
      { "SYNC_MAX_PAGES" => " 7 ", "SYNC_EXTRA_PAGES" => "45", "IMPORT_AUTOMATION" => " Dry_Run ", "FEEDS_PUBLIC" => "yes",
        "SHOPIFY_SHOP_DOMAIN" => "https://Test-Shop.myshopify.com/", "REPORT_TO" => "someone@example.com" }
    end

    def readings = FeedSettings::Registry.movable.to_h { |definition| [ definition.key, FeedSettings::Save.in_effect(definition) ] }

    it "copies every value Heroku holds that the page would accept, as the page would save it, and changes no value in effect" do
      owner!
      with_environment(heroku) do
        before = readings
        get "/admin/settings/takeover"
        expect(page.at_css("#candidate-SYNC_MAX_PAGES").text).to include("7")
        expect(page.at_css("#candidate-SYNC_EXTRA_PAGES").text).to include("Stays in Heroku")
        expect(page.at_css("#candidate-REPORT_TO").text.squish).to include("set")
        expect(response.body).not_to include("someone@example.com")

        post "/admin/settings/takeover", params: { basis: page.at_css("input[name='basis']")["value"], shop: "test-shop.myshopify.com", password: password }

        expect(response).to redirect_to("/admin/settings#takeover")
        expect(flash[:notice]).to include("Taken over from Heroku:", "No value in effect changed.", "Stays in Heroku: SYNC_EXTRA_PAGES")
        expect(Setting.order(:key).pluck(:key, :value)).to eq([ %w[FEEDS_PUBLIC true], %w[IMPORT_AUTOMATION dry_run], [ "REPORT_TO", "someone@example.com" ],
                                                               %w[SHOPIFY_SHOP_DOMAIN test-shop.myshopify.com], %w[SYNC_MAX_PAGES 7] ])
        expect(readings).to eq(before)
        expect(SettingChange.pluck(:action).uniq).to eq([ "taken_over" ])

        follow_redirect!
        expect(page.at_css("#overridden pre").text).to eq("heroku config:unset IMPORT_AUTOMATION FEEDS_PUBLIC SHOPIFY_SHOP_DOMAIN SYNC_MAX_PAGES REPORT_TO")

        # Again: nothing new, nothing changes.
        get "/admin/settings/takeover"
        post "/admin/settings/takeover", params: { basis: page.at_css("input[name='basis']")&.[]("value").to_s, password: password }
        expect(SettingChange.count).to eq(5)
      end
    end

    it "is the owners': an administrator who is not one gets neither the page nor the copy" do
      helper!
      with_environment(heroku) do
        get "/admin/settings"
        expect(page.at_css("a[href='/admin/settings/takeover']")).to be_nil
        expect(page.at_css("#takeover")).to be_nil

        get "/admin/settings/takeover"
        expect(response).to redirect_to("/admin/settings")
        expect(flash[:alert]).to eq(Admin::SettingsController::NOT_OWNER)

        post "/admin/settings/takeover", params: { basis: FeedSettings::Takeover.new(by: AdminUser.last).basis(FeedSettings::Takeover.new(by: AdminUser.last).candidates), password: password }
        expect(response).to redirect_to("/admin/settings")
      end

      expect(Setting.count + SettingChange.count).to eq(0)
    end

    it "copies nothing with a wrong password, or where the values changed since the page was shown" do
      owner!
      with_environment(heroku) do
        get "/admin/settings/takeover"
        basis = page.at_css("input[name='basis']")["value"]

        post "/admin/settings/takeover", params: { basis: basis, shop: "test-shop.myshopify.com", password: "wrong-horse-battery-staple" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(Setting.count).to eq(0)

        with_environment("SYNC_DETAIL_LIMIT" => "30") do
          post "/admin/settings/takeover", params: { basis: basis, shop: "test-shop.myshopify.com", password: password }
        end
        expect(flash[:alert]).to include("The values changed since the page was shown")
        expect(Setting.count).to eq(0)
      end
    end
  end

  describe "the logs" do
    # Debug logging, SQL included (AGENTS.md: no personal value and no
    # password in a log): the value is filtered in the parameters, the query
    # string and the SQL; the password is never there.
    it "keeps a personal value and the password out of them, at debug level" do
      log = capture_log(level: :debug)
      owner!

      patch "/admin/settings/REPORT_TO", params: { value: "someone@example.com" }
      get "/admin/settings/SCRAPER_CONTACT/confirm", params: { value: "contact@example.com" }
      confirm("SCRAPER_CONTACT", value: "contact@example.com")
      confirm("SCRAPER_CONTACT", value: "other@example.com", password: "wrong-horse-battery-staple")

      expect(Setting.order(:key).pluck(:key)).to eq(%w[REPORT_TO SCRAPER_CONTACT])
      output = log.string
      expect(output).to include('INSERT INTO "settings"', 'INSERT INTO "setting_changes"', "settings.changed", "settings.reauth_failed")
      expect(output).to match(/Parameters: \{.*"value"\s*=>\s*"\[FILTERED\]"/)
      expect(output).to match(/INSERT INTO "settings".*\["value", "\[FILTERED\]"\]/)
      expect(output).to include("/admin/settings/SCRAPER_CONTACT/confirm?value=[FILTERED]")
      expect(output).not_to include("someone@example.com", "contact@example.com", "other@example.com", "contact%40example.com", "someone%40")
      expect(output).not_to include(password, "wrong-horse-battery-staple")
    end
  end

  describe "no lock-out" do
    it "lets an administrator sign in and open the page whatever the OAuth hosts and MCP origins say" do
      owner!
      confirm("OAUTH_REDIRECT_HOSTS", value: "claude.ai")
      confirm("MCP_ALLOWED_ORIGINS", value: "https://claude.ai")
      delete admin_logout_path

      sign_in_admin(AdminUser.find_by(email: "owner@example.com"))
      get "/admin/settings"

      expect(response).to have_http_status(:ok)
      expect(FeedSettings.oauth_redirect_hosts).to eq([ "claude.ai" ])
    end
  end

  describe "secrets on the new pages" do
    it "shows no secret's value on the confirmation and takeover pages" do
      owner!
      secrets = FeedSettings::Registry.secrets.to_h { |definition| [ definition.key, "MARKER#{definition.key.delete('_')}VALUE" ] }
      with_environment(secrets.merge("DATABASE_URL" => nil, "SYNC_MAX_PAGES" => "7")) do
        bodies = []
        get "/admin/settings/takeover"
        bodies << response.body
        get "/admin/settings/SMTP_ADDRESS/confirm", params: { value: "smtp.example.com" }
        bodies << response.body
        bodies.each { |body| expect(body).not_to include("MARKER") }
      end
    end
  end
end
