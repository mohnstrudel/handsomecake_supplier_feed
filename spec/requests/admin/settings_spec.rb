require "rails_helper"

# The settings page (#76): every setting with its description, the value in
# effect, its source, its default and what the page accepts, and no secret.
# The reading of part 1; the forms, the confirmation of an owner switch with
# the password, and the takeover of part 2 are in settings_saving_spec.rb.
RSpec.describe "Admin settings", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  def page = Nokogiri::HTML(response.body)
  def row(key) = page.at_css("#setting-#{key}")
  def row_text(key) = row(key)&.text&.squish

  before { sign_in_admin }

  describe "the list" do
    it "shows every setting but the development ones, grouped, owner switches first" do
      get "/admin/settings"

      expect(response).to have_http_status(:ok)
      keys = page.css("tr[id^='setting-']").map { |tr| tr["id"].delete_prefix("setting-") }
      expected = FeedSettings::Registry.all.reject { |definition| definition.stays == :development }.map(&:key)
      expect(keys).to match_array(expected)
      expect(page.css("section[id^='group-']").map { |section| section["id"] }.first).to eq("group-releases")
      expect(page.css("section[id^='group-']").map { |section| section["id"] }.last).to eq("group-heroku")
      expect(keys).not_to include("DATABASE_NAME", "TEST_ENV_NUMBER")
      expect(page.at_css("nav a[href='/admin/settings']")).to be_present
    end

    it "shows each setting's description, value, source, default and range" do
      with_environment("SYNC_MAX_PAGES" => "7") do
        get "/admin/settings"
      end

      text = row_text("SYNC_MAX_PAGES")
      expect(text).to include("Pages a scan", FeedSettings::Registry["SYNC_MAX_PAGES"].description, "7 from Heroku", "10", "1 to 30")
      expect(row_text("SYNC_EXTRA_PAGES")).to include("1 from default", "0 to 5")
      expect(row_text("IMPORT_AUTOMATION")).to include("owner switch", "off from default", "off, dry_run, drafts")
      expect(row("IMPORT_AUTOMATION").css("details code").map(&:text)).to include("dry_run", "IMPORT_AUTOMATION_SHOP")
    end

    it "says of each setting in plain words what it means, before the exact description, which is folded" do
      get "/admin/settings"

      shown = page.css("tr[id^='setting-']").map { |tr| tr["id"].delete_prefix("setting-") }
      expect(Admin::SettingsHelper::IN_SHORT.keys).to match_array(shown)
      expect(row_text("IMPORT_AUTOMATION_SHOP")).to include("The shop the hourly run may write to. Without it the run writes nothing to a shop.")
      Admin::SettingsHelper::IN_SHORT.each_value { |sentence| expect(sentence).not_to match(/`|_|\bOAuth|\bcron|bin\/rails/) }
      expect(page.css("tr[id^='setting-'] > td:first-child > p").map(&:text)).to eq(shown.map { |key| Admin::SettingsHelper::IN_SHORT.fetch(key) })
      expect(page.css("tr[id^='setting-'] details[open]")).to be_empty
    end

    it "names the page as the source of a saved value, and says when a saved value is no longer accepted" do
      with_environment("SYNC_MAX_PAGES" => "7", "IMPORT_AUTOMATION" => "dry_run") do
        save_setting("SYNC_MAX_PAGES", "4")
        store_setting_row("IMPORT_AUTOMATION", "publish")

        get "/admin/settings"
      end

      expect(row_text("SYNC_MAX_PAGES")).to include("4 from page")
      expect(row_text("IMPORT_AUTOMATION")).to include("off from default (the saved value is no longer accepted)", "the default holds, not Heroku's value")
      expect(page.at_css("#invalid").text).to include("IMPORT_AUTOMATION")
    end

    it "marks a Heroku value the page would not accept, and says it is read as before" do
      with_environment("SYNC_MAX_PAGES" => "45", "RAILS_LOG_LEVEL" => "debug", "SCRAPER_USER_AGENT" => "Mozilla/5.0 (X11)") do
        get "/admin/settings"
      end

      expect(row("SYNC_MAX_PAGES").at_css("[data-mark='not-accepted']").text.squish)
        .to eq("Heroku says 45; the page would not accept it (is not between 1 and 30). It is read as before.")
      expect(row_text("SYNC_MAX_PAGES")).to include("45 from Heroku")
      expect(row("RAILS_LOG_LEVEL").at_css("[data-mark='not-accepted']")).to be_present
      expect(row("SCRAPER_USER_AGENT").at_css("[data-mark='not-accepted']").text).to include("does not start with HandsomeCakeSupplierFeed/")
      expect(page.at_css("#refused").text).to include("SYNC_MAX_PAGES", "RAILS_LOG_LEVEL", "SCRAPER_USER_AGENT")
      expect(row("SYNC_EXTRA_PAGES").at_css("[data-mark='not-accepted']")).to be_nil
    end

    it "says of a setting read at the start what this process started with, and that a change waits for a restart" do
      get "/admin/settings"

      expect(row_text("RAILS_MAX_THREADS")).to include("takes effect after the next restart", "In effect in this process since", ": 3")
      expect(row_text("SMTP_ADDRESS")).to include("takes effect after the next restart")
      expect(row_text("SYNC_MAX_PAGES")).not_to include("takes effect after the next restart")
    end

    it "filters by key, label and description" do
      get "/admin/settings", params: { q: "RETR" }

      keys = page.css("tr[id^='setting-']").map { |tr| tr["id"].delete_prefix("setting-") }
      expect(keys).to include("HTTP_MAX_RETRIES", "HTTP_RETRY_BASE_DELAY", "RETRY_BATCH_SIZE", "HTTP_MAX_RETRY_AFTER")
      expect(keys).not_to include("SYNC_MAX_PAGES")

      get "/admin/settings", params: { q: "Puma threads" }
      expect(page.css("tr[id^='setting-']").map { |tr| tr["id"] }).to eq([ "setting-RAILS_MAX_THREADS" ])

      # The sentence the page shows of a setting, not in its description.
      get "/admin/settings", params: { q: "sign in again" }
      expect(page.css("tr[id^='setting-']").map { |tr| tr["id"] }).to include("setting-ADMIN_SESSION_TTL_DAYS")

      get "/admin/settings", params: { q: "no such words" }
      expect(page.text).to include("No setting matches.")
    end
  end

  describe "a setting's page" do
    it "shows the description, what is accepted, the default, Heroku's value and what is saved" do
      with_environment("HTTP_OPEN_TIMEOUT" => "12") do
        get "/admin/settings/HTTP_OPEN_TIMEOUT"
      end

      expect(response).to have_http_status(:ok)
      text = page.text.squish
      expect(text).to include("HTTP_OPEN_TIMEOUT", "Connection timeout", "12 from Heroku", "Saved on this page nothing", "Heroku's config var 12",
                              "Default 10", "The page accepts 1 to 60 s")
    end

    it "is not found for a name that is not a setting, or one of the development only" do
      get "/admin/settings/NO_SUCH_SETTING"
      expect(response).to have_http_status(:not_found)

      get "/admin/settings/DATABASE_NAME"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "secrets and personal values" do
    # A value per secret and personal setting, made of letters no page is
    # made of, so that any six of them in a row would be a leak.
    let(:markers) do
      (FeedSettings::Registry.secrets + FeedSettings::Registry.personal + FeedSettings::Registry.all.select { |definition| definition.stays == :seeding })
        .map(&:key).uniq.to_h do |key|
          [ key, (Digest::SHA256.hexdigest(key) * 2).chars.map { |digit| "JKQWXZ"[digit.to_i(16) % 6] }.join[0, 41] ]
        end
    end

    it "shows a secret, a personal value and a seeding note as set or not set, never a value, a part of one or its length" do
      bodies = []
      with_environment(markers.merge("DATABASE_URL" => nil)) do
        save_setting("REPORT_TO", "someone@example.com")
        get "/admin/settings"
        bodies << response.body
        (markers.keys + %w[REPORT_TO MAIL_FROM SCRAPER_CONTACT]).uniq.each do |key|
          get "/admin/settings/#{key}"
          expect(response).to have_http_status(:ok)
          bodies << response.body
        end
        get "/admin/settings", params: { q: "secret" }
        bodies << response.body
      end

      bodies.each do |body|
        markers.each_value do |value|
          leaks = value.chars.each_cons(6).map(&:join).uniq.select { |part| body.include?(part) }
          expect(leaks).to eq([])
        end
        expect(body).not_to include("someone@example.com")
        expect(body).not_to match(/\b41\s*(characters|chars|long)\b/i)
      end
      get "/admin/settings"
      expect(row_text("OPENAI_API_KEY")).to include("not set")
      expect(row_text("REPORT_TO")).to include("set from page")
    end
  end

  # Part 1 had no route that writes; part 2 adds the forms, and a GET of
  # the page still writes nothing.
  describe "reading" do
    it "writes nothing, sends nothing and queues nothing on a GET" do
      before = [ Setting.count, SettingChange.count, AdminUser.pluck(:owner) ]

      get "/admin/settings"
      get "/admin/settings/IMPORT_AUTOMATION"
      get "/admin/settings/takeover"
      get "/admin/settings/IMPORT_AUTOMATION/confirm", params: { value: "drafts" }

      expect([ Setting.count, SettingChange.count, AdminUser.pluck(:owner) ]).to eq(before)
      expect(enqueued_jobs).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "is shown with the admin session only" do
      delete admin_logout_path

      get "/admin/settings"

      expect(response).to redirect_to("/admin/login")
    end
  end
end
