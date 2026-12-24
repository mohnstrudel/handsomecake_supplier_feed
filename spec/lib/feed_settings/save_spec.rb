require "rails_helper"

# The one writer of settings and setting_changes (#76, part 2): strict,
# refused never clamped, the owner on the confirmation page for an owner
# switch, the guards against a lock-out, another shop and another crawler,
# and two rows and one event, nothing else.
RSpec.describe FeedSettings::Save do
  include ActiveJob::TestHelper

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  def push(dry_run:) = create(:prepared_product).shop_pushes.create!(dry_run: dry_run, status: dry_run ? "planned" : "done", started_by: "owner@example.com", steps: [], finished_at: 1.minute.ago)

  let(:owner) { create_owner(email: "owner@example.com") }
  let(:helper) { create(:admin_user, email: "helper@example.com") }

  let(:password) { AdminHelpers::ADMIN_PASSWORD }

  def plain(by = helper, hosts: nil, password: nil) = described_class.new(by: by, hosts: hosts, password: password)

  def tables
    [ Setting, SettingChange, AdminUser, ImportRun, SyncRun, ShopPush, ShopProduct, ScheduledDraft, PreparedProduct, Product,
      AiRequest, DailyReport, AutomationStop ].to_h { |model| [ model.name, model.order(:id).map(&:attributes) ] }
  end

  describe "a setting that is not an owner switch" do
    it "saves the canonical value and writes one change, with who and the values before and after" do
      with_environment("SYNC_MAX_PAGES" => "7") do
        result = plain.save("SYNC_MAX_PAGES", " 12 ")

        expect(result).to be_ok
        expect(Setting.sole).to have_attributes(key: "SYNC_MAX_PAGES", value: "12", saved_by: "helper@example.com")
        expect(result.change).to have_attributes(
          key: "SYNC_MAX_PAGES", action: "saved", old_value: "7", new_value: "12", source_before: "heroku", source_after: "page",
          owner_switch: false, values_kept: true, changed_by: "helper@example.com"
        )
        expect(FeedSettings.sync_max_pages).to eq(12)
      end
    end

    it "refuses a value outside its type or range with a message, never clamps it, and leaves the row as it was" do
      plain.save("SYNC_MAX_PAGES", "12")

      [ [ "SYNC_MAX_PAGES", "31", "is not between 1 and 30" ], [ "SYNC_MAX_PAGES", "0", "is not between 1 and 30" ],
        [ "SYNC_MAX_PAGES", "ten", "is not a whole number" ], [ "HTTP_MAX_RETRIES", "4", "is not between 0 and 3" ],
        [ "SYNC_MIN_REQUEST_INTERVAL", "4.9", "is not between 5 and 600" ], [ "SYNC_MIN_REQUEST_INTERVAL", "0", "is not between 5 and 600" ],
        [ "AI_DAILY_BUDGET_USD", "1.005", "is not an amount with at most two decimals" ], [ "AI_DAILY_BUDGET_USD", "100.01", "is not between 0 and 100" ],
        [ "ADMIN_SESSION_TTL_DAYS", "0", "is not between 1 and 90" ], [ "REPORT_TIME", "02:30", "is not between 03:00 and 23:30" ],
        [ "REPORT_TO", "a@example.com, not an address", "holds an entry that is not an e-mail address" ],
        [ "REPORT_TO", "a@example.com, , b@example.com", "holds an empty entry" ], [ "BUSINESS_TIME_ZONE", "Mars/Olympus", "is not a time zone" ],
        [ "AI_REASONING_EFFORT", "extreme", "is not one of" ], [ "NOT_FOUND_THRESHOLD", "1", "is not between 2 and 20" ],
        [ "SYNC_MAX_PAGES", "", "is empty" ], [ "RAILS_LOG_LEVEL", "debug", "is not one of info, warn, error" ] ].each do |key, value, reason|
        result = plain.save(key, value)

        expect(result).not_to be_ok, "#{key}=#{value}"
        expect(result.message).to include(key, reason)
      end
      expect(Setting.pluck(:key, :value)).to eq([ %w[SYNC_MAX_PAGES 12] ])
      expect(SettingChange.count).to eq(1)
    end

    it "refuses a model without a price for today, and takes one with a price or none for the fallback" do
      seed_ai_prices
      expect(plain.save("AI_CONTENT_MODEL", "gpt-unpriced-9").message).to include("names a model without a price for today")
      expect(plain.save("AI_CONTENT_MODEL", "gpt-6.1-terra")).to be_ok
      expect(plain.save("AI_FALLBACK_MODEL", "none")).to be_ok
      expect(FeedSettings.ai_fallback_model).to be_nil
    end

    it "clears the saved value, so that Heroku's value holds again, and records it" do
      with_environment("SYNC_MAX_PAGES" => "7") do
        plain.save("SYNC_MAX_PAGES", "12")
        result = plain.clear("SYNC_MAX_PAGES")

        expect(result).to be_ok
        expect(Setting.count).to eq(0)
        expect(result.change).to have_attributes(action: "cleared", old_value: "12", new_value: "7", source_before: "page", source_after: "heroku")
        expect(FeedSettings.sync_max_pages).to eq(7)
      end
    end

    it "writes nothing where nothing changes" do
      plain.save("SYNC_MAX_PAGES", "12")

      expect(plain.save("SYNC_MAX_PAGES", "12")).to have_attributes(ok?: true, changed?: false)
      expect(plain.clear("SYNC_EXTRA_PAGES")).to have_attributes(ok?: true, changed?: false)
      expect(SettingChange.count).to eq(1)
    end

    it "refuses a stale basis, and takes the one of the row it was shown with" do
      basis = described_class.basis("SYNC_MAX_PAGES")
      plain.save("SYNC_MAX_PAGES", "12")

      expect(plain.save("SYNC_MAX_PAGES", "13", basis: basis).message).to eq(described_class::STALE)
      expect(plain.save("SYNC_MAX_PAGES", "13", basis: described_class.basis("SYNC_MAX_PAGES"))).to be_ok
    end

    it "refuses an administrator that no longer exists" do
      gone = create(:admin_user)
      save = plain(gone)
      gone.destroy!

      expect(save.save("SYNC_MAX_PAGES", "12").message).to eq("The administrator no longer exists.")
      expect(Setting.count).to eq(0)
    end

    it "refuses a key that is not a setting the page takes, a secret least of all" do
      %w[SMTP_PASSWORD OPENAI_API_KEY DATABASE_URL ADMIN_EMAIL RAILS_ENV FNC_ROBOTS_POLICY NO_SUCH_SETTING].each do |key|
        expect(plain.save(key, "x").message).to eq("#{key} is not a setting the page takes")
        expect(plain.clear(key)).not_to be_ok
      end
      expect(Setting.count + SettingChange.count).to eq(0)
    end
  end

  describe "an owner switch" do
    it "is saved by an owner on the confirmation page, with the basis and the shop's domain" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        result = confirmed_save("IMPORT_AUTOMATION", "dry_run", owner: owner)

        expect(result).to be_ok
        expect(result.change).to have_attributes(owner_switch: true, new_value: "dry_run", old_value: "off", changed_by: "owner@example.com")
        expect(FeedSettings.import_automation_stage).to eq("dry_run")
      end
    end

    it "is refused for an administrator who is not an owner, whatever the request says" do
      save = plain(helper, password: password)
      options = { basis: described_class.basis("IMPORT_AI_ENABLED") }

      expect(save.save("IMPORT_AI_ENABLED", "true", **options).message).to eq(described_class::OWNER_ONLY)
      expect(save.clear("APP_HOST", **options)).not_to be_ok
      expect(Setting.count + SettingChange.count).to eq(0)
    end

    # Review of #76, fix 8: Save checks the password itself; nothing a caller says stands in for it.
    it "is refused for an owner without the password or with a wrong one, and for an owner whose mark was taken away meanwhile" do
      basis = described_class.basis("IMPORT_AI_ENABLED")
      expect(plain(owner).save("IMPORT_AI_ENABLED", "true", basis: basis).message).to eq(FeedSettings::Reauth::WRONG)
      expect(plain(owner, password: "").save("IMPORT_AI_ENABLED", "true", basis: basis).message).to eq(FeedSettings::Reauth::WRONG)
      expect(plain(owner, password: "wrong-horse-battery-staple").clear("IMPORT_AI_ENABLED", basis: basis)).to be_reauth_failed
      expect { plain(owner).save("IMPORT_AI_ENABLED", "true", basis: basis, confirmed: true) }.to raise_error(ArgumentError, /confirmed/)
      expect(ReauthFailure.where(admin_user: owner).count).to eq(3)

      save = plain(owner, password: password)
      AdminUser.where(id: owner.id).update_all(owner: false)
      expect(save.save("IMPORT_AI_ENABLED", "true", basis: basis).message).to eq(described_class::OWNER_ONLY)
      expect(Setting.count + SettingChange.count).to eq(0)
    end

    it "keeps the password out of what it shows of itself, and out of the log" do
      log = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))
      save = plain(owner, password: "wrong-horse-battery-staple")
      result = save.save("IMPORT_AI_ENABLED", "true", basis: described_class.basis("IMPORT_AI_ENABLED"))

      expect([ save.inspect, save.to_s, result.inspect, result.message, log.string ].join).not_to include("horse")
      expect(log.string).to include("settings.reauth_failed", %("admin":#{owner.id}))
    end

    it "checks the password once per save, before it reads the value, and counts nothing for a setting that needs none" do
      allow(owner).to receive(:authenticate).and_call_original
      save = plain(owner, password: password)
      save.save("IMPORT_AI_ENABLED", "true", basis: described_class.basis("IMPORT_AI_ENABLED"))
      save.save("IMPORT_AI_ENABLED", "nonsense", basis: described_class.basis("IMPORT_AI_ENABLED"))
      plain(owner, password: "wrong").save("SYNC_MAX_PAGES", "12")

      expect(owner).to have_received(:authenticate).once
      expect(ReauthFailure.count).to eq(0)
      expect(FeedSettings.sync_max_pages).to eq(12)
    end

    it "needs the basis: none, or a stale one, is refused" do
      save = plain(owner, password: password)

      expect(save.save("IMPORT_AI_ENABLED", "true").message).to eq(described_class::STALE)
      stale = described_class.basis("IMPORT_AI_ENABLED")
      confirmed_save("IMPORT_AI_ENABLED", "true", owner: owner)
      expect(save.save("IMPORT_AI_ENABLED", "false", basis: stale).message).to eq(described_class::STALE)
      expect(FeedSettings.import_ai_enabled?).to be(true)
    end

    it "needs the shop's domain the page named, for a switch that names the shop" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        options = { basis: described_class.basis("SHOPIFY_ADMIN_PUSH_ENABLED") }

        expect(plain(owner, password: password).save("SHOPIFY_ADMIN_PUSH_ENABLED", "true", **options, domain: "other-shop.myshopify.com").message).to eq(described_class::OTHER_SHOP)
        expect(plain(owner, password: password).save("SHOPIFY_ADMIN_PUSH_ENABLED", "true", **options).message).to eq(described_class::OTHER_SHOP)
        expect(plain(owner, password: password).save("SHOPIFY_ADMIN_PUSH_ENABLED", "true", **options, domain: "test-shop.myshopify.com")).to be_ok
      end
    end

    it "saves a switch marked for production in production and in the specs, never in a development environment" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("development"))

      FeedSettings::Registry.owner_switches.select(&:production_only).each do |definition|
        value = definition.type == :boolean ? "true" : (definition.key == "IMPORT_AUTOMATION" ? "dry_run" : "test-shop.myshopify.com")
        expect(confirmed_save(definition.key, value, owner: owner).message).to eq("#{definition.key} #{described_class::PRODUCTION_ONLY}")
      end
      expect(Setting.count).to eq(0)
    end
  end

  describe "the guards" do
    it "keeps the host of the request in APP_HOST, and refuses a list that would leave it out" do
      expect(confirmed_save("APP_HOST", "other.example.com", owner: owner, hosts: "feed.example.com").message)
        .to include("APP_HOST must keep feed.example.com")
      expect(confirmed_save("APP_HOST", "feed.example.com, other.example.com", owner: owner, hosts: "feed.example.com")).to be_ok
      expect(confirmed_save("APP_HOST", ".example.com", owner: owner, hosts: "feed.example.com")).to be_ok
      expect(confirmed_save("APP_HOST", "a.example.com", owner: owner, hosts: nil).message).to include("without the host of the request")
      expect(confirmed_save("APP_HOST", "feed.example.com, , x.example.com", owner: owner, hosts: "feed.example.com").message).to include("holds an empty entry")
    end

    # Review of #76, fix 3: Rails' host check asks for the Host header and a forwarded host alike.
    it "keeps every host the request came in under: the Host header and a forwarded host" do
      hosts = [ "internal.example.com:8080", "feed.example.com" ]

      expect(confirmed_save("APP_HOST", "feed.example.com", owner: owner, hosts: hosts).message)
        .to include("APP_HOST must keep internal.example.com, the host this page came in under")
      expect(confirmed_save("APP_HOST", "internal.example.com", owner: owner, hosts: hosts).message).to include("APP_HOST must keep feed.example.com")
      expect(confirmed_save("APP_HOST", "feed.example.com, internal.example.com", owner: owner, hosts: hosts)).to be_ok
    end

    it "refuses a clearing of APP_HOST that leaves Heroku's list without the host, and takes one with it or with no list" do
      confirmed_save("APP_HOST", "feed.example.com", owner: owner, hosts: "feed.example.com")

      with_environment("APP_HOST" => "old.example.com") do
        expect(confirmed_save("APP_HOST", nil, owner: owner, hosts: "feed.example.com", clear: true).message).to include("APP_HOST must keep feed.example.com")
      end
      with_environment("APP_HOST" => nil) do
        expect(confirmed_save("APP_HOST", nil, owner: owner, hosts: "feed.example.com", clear: true)).to be_ok
      end
    end

    it "fixes SHOPIFY_SHOP_DOMAIN once the app holds a product of the shop or wrote to it" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok

        push(dry_run: false)
        result = confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner)
        expect(result.message).to eq(described_class::MIGRATION)
        expect(FeedSettings.shopify_shop_domain).to eq("test-shop.myshopify.com")

        # A clearing that leaves the same domain passes; one that leaves another does not.
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", nil, owner: owner, clear: true)).to be_ok
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)
      end
    end

    it "lets the first domain, and another one before any write, be saved" do
      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "first-shop.myshopify.com", owner: owner)).to be_ok
      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "second-shop.myshopify.com", owner: owner)).to be_ok

      push(dry_run: true)
      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "third-shop.myshopify.com", owner: owner)).to be_ok

      prepared = create(:prepared_product)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "existing", linked_by: "owner@example.com")
      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "fourth-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION)
      with_environment("SHOPIFY_SHOP_DOMAIN" => "fourth-shop.myshopify.com") do
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", nil, owner: owner, clear: true).message).to eq(described_class::MIGRATION)
      end
    end

    # Review of #76, fix 6: a clearing to none and a save of another domain afterwards is the same move.
    it "refuses moving the shop in two steps: a clearing to none, then another domain" do
      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok
      push(dry_run: false)

      expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", nil, owner: owner, clear: true).message).to eq(described_class::MIGRATION)
      expect(FeedSettings.shopify_shop_domain).to eq("test-shop.myshopify.com")

      # Heroku held none when the app wrote; a clearing to Heroku's same domain passes, another one does not.
      with_environment("SHOPIFY_SHOP_DOMAIN" => "Test-Shop.myshopify.com") do
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", nil, owner: owner, clear: true)).to be_ok
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION)
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => nil) do
        expect(FeedSettings.shopify_shop_domain).to be_nil
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION)
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok
      end
    end

    it "takes the shop the app wrote to from its newest write, also where the settings never named it" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        preview = push(dry_run: true)
        ShopPushRequest.create!(prepared_product: preview.prepared_product, requested_by: "owner@example.com", confirms: preview,
                                shop_domain: "test-shop.myshopify.com", dry_run: false)
        push(dry_run: false)
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => nil) do
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION)
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok
      end
    end

    # Review of #115: a franchise's entry is a write to the shop as a pushed product is.
    it "fixes the domain once the app created a franchise's entry in the shop, or may have, and not for an attempt that sent nothing" do
      attempt = lambda do |status, id: nil|
        FranchisePush.create!(franchise_name: "Sakamoto Days", requested_by: "owner@example.com", shop_domain: "test-shop.myshopify.com",
                              status: status, shopify_metaobject_id: id, detail: "What came of it.", started_at: Time.current, finished_at: Time.current)
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        attempt.call("linked", id: "gid://shopify/Metaobject/4")
        %w[similar blocked refused failed].each { |status| attempt.call(status) }
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner)).to be_ok
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok
      end

      %w[created unknown].each do |status|
        FranchisePush.delete_all
        attempt.call(status, id: ("gid://shopify/Metaobject/5" if status == "created"))

        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION), status
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", nil, owner: owner, clear: true).message).to eq(described_class::MIGRATION)
        expect(FeedSettings.shopify_shop_domain).to eq("test-shop.myshopify.com")
      end
    end

    it "takes the shop the app wrote to from a franchise's entry it created, also where the settings never named it" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        FranchisePush.create!(franchise_name: "Sakamoto Days", requested_by: "owner@example.com", shop_domain: "test-shop.myshopify.com", status: "created",
                              shopify_metaobject_id: "gid://shopify/Metaobject/5", detail: "Created.", started_at: Time.current, finished_at: Time.current)
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => nil) do
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "other-shop.myshopify.com", owner: owner).message).to eq(described_class::MIGRATION)
        expect(confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)).to be_ok
      end
    end

    it "takes only the configured shop for the drafts" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        expect(confirmed_save("IMPORT_AUTOMATION_SHOP", "other-shop.myshopify.com", owner: owner).message).to include("it is chosen, not typed")
        expect(confirmed_save("IMPORT_AUTOMATION_SHOP", "test-shop.myshopify.com", owner: owner)).to be_ok
      end
      with_environment("SHOPIFY_SHOP_DOMAIN" => nil) do
        expect(confirmed_save("IMPORT_AUTOMATION_SHOP", "test-shop.myshopify.com", owner: owner).message).to include("it is chosen, not typed")
      end
    end

    it "keeps the User-Agent's product token, so that the app never says it is another crawler" do
      [ "Mozilla/5.0 (Windows NT 10.0)", "Googlebot/2.1", "HandsomeCakeSupplierFeedX/1.0", "handsomecakesupplierfeed/1.0" ].each do |agent|
        expect(confirmed_save("SCRAPER_USER_AGENT", agent, owner: owner)).not_to be_ok, agent
      end
      expect(confirmed_save("SCRAPER_USER_AGENT", "HandsomeCakeSupplierFeed/1.1 (catalog sync)", owner: owner)).to be_ok
      expect(FeedSettings.user_agent_token).to eq("HandsomeCakeSupplierFeed")
    end

    it "keeps the supplier-facing ranges no more insistent than today's defaults" do
      { "HTTP_MAX_RETRIES" => "4", "HTTP_RETRY_BASE_DELAY" => "1.9", "SYNC_MIN_REQUEST_INTERVAL" => "4", "ROBOTS_CACHE_TTL_SECONDS" => "86401" }.each do |key, value|
        expect(plain.save(key, value)).not_to be_ok, key
      end
    end

    it "keeps the backoff's cap at or above its base, and the API's page size at or below its largest page" do
      plain.save("HTTP_RETRY_BASE_DELAY", "30")
      expect(plain.save("HTTP_MAX_BACKOFF", "20").message).to eq("HTTP_MAX_BACKOFF must not be below HTTP_RETRY_BASE_DELAY")
      expect(plain.save("HTTP_MAX_BACKOFF", "30")).to be_ok
      expect(plain.save("HTTP_RETRY_BASE_DELAY", "31").message).to eq("HTTP_MAX_BACKOFF must not be below HTTP_RETRY_BASE_DELAY")

      plain.save("API_PAGE_SIZE_DEFAULT", "50")
      expect(plain.save("API_PAGE_SIZE_MAX", "40").message).to eq("API_PAGE_SIZE_DEFAULT must not be above API_PAGE_SIZE_MAX")
    end

    it "keeps the database pool above the threads" do
      plain.save("RAILS_MAX_THREADS", "5")
      expect(plain.save("DB_POOL", "9").message).to eq("DB_POOL must be at least RAILS_MAX_THREADS + JOB_THREADS + 2")
      expect(plain.save("DB_POOL", "10")).to be_ok
      expect(plain.save("JOB_THREADS", "4").message).to eq("DB_POOL must be at least RAILS_MAX_THREADS + JOB_THREADS + 2")
    end
  end

  describe "the task's clearing" do
    it "clears, an owner switch too, and saves nothing" do
      confirmed_save("IMPORT_AI_ENABLED", "true", owner: owner)
      task = described_class.new(by: "operator")

      expect(task.save("SYNC_MAX_PAGES", "3").message).to include("saved on the settings page only")
      result = task.clear("IMPORT_AI_ENABLED")
      expect(result).to be_ok
      expect(result.change).to have_attributes(action: "cleared", changed_by: "operator", note: "bin/rails settings:clear")
      expect(Setting.count).to eq(0)
    end
  end

  describe "the takeover" do
    it "copies the value in effect as the page would save it, and changes no value in effect" do
      with_environment("SYNC_MAX_PAGES" => " 7 ", "FEEDS_PUBLIC" => "yes", "IMPORT_AUTOMATION_LIMIT" => "500",
                       "SHOPIFY_SHOP_DOMAIN" => "https://Test-Shop.myshopify.com/") do
        before = %w[SYNC_MAX_PAGES FEEDS_PUBLIC IMPORT_AUTOMATION_LIMIT SHOPIFY_SHOP_DOMAIN].to_h { |key| [ key, described_class.in_effect(FeedSettings::Registry[key]) ] }

        expect(plain.take_over("SYNC_MAX_PAGES")).to be_ok
        expect(plain.take_over("IMPORT_AUTOMATION_LIMIT")).to be_ok
        expect(plain(owner, password: password).take_over("FEEDS_PUBLIC")).to be_ok
        expect(plain(owner, password: password).take_over("SHOPIFY_SHOP_DOMAIN", domain: "test-shop.myshopify.com")).to be_ok

        expect(Setting.order(:key).pluck(:key, :value)).to eq([ %w[FEEDS_PUBLIC true], %w[IMPORT_AUTOMATION_LIMIT 100], %w[SHOPIFY_SHOP_DOMAIN test-shop.myshopify.com],
                                                               %w[SYNC_MAX_PAGES 7] ])
        expect(before.to_h { |key, _| [ key, described_class.in_effect(FeedSettings::Registry[key]) ] }).to eq(before)
        expect(SettingChange.pluck(:action).uniq).to eq([ "taken_over" ])
        expect(SettingChange.where(key: "SYNC_MAX_PAGES").sole).to have_attributes(old_value: "7", new_value: "7", source_before: "heroku", source_after: "page")
      end
    end

    it "skips a value the page would not accept, one saved already, and one Heroku does not hold, and says why" do
      plain.save("SYNC_EXTRA_PAGES", "2")
      with_environment("SYNC_MAX_PAGES" => "45", "SYNC_EXTRA_PAGES" => "3", "AI_CONTENT_MODEL" => "gpt-unpriced-9") do
        expect(plain.take_over("SYNC_MAX_PAGES").message).to include("stays in Heroku: the page would not accept its value")
        expect(plain.take_over("SYNC_EXTRA_PAGES").message).to include("has a value saved on the page already")
        expect(plain.take_over("SYNC_DETAIL_LIMIT").message).to include("has no value in Heroku")
        seed_ai_prices
        expect(plain.take_over("AI_CONTENT_MODEL").message).to include("without a price")
      end
      expect(Setting.pluck(:key)).to eq([ "SYNC_EXTRA_PAGES" ])
    end

    it "needs the owner for an owner switch" do
      with_environment("IMPORT_AI_ENABLED" => "true") do
        expect(plain.take_over("IMPORT_AI_ENABLED").message).to eq(described_class::OWNER_ONLY)
        expect(plain(helper, password: password).take_over("IMPORT_AI_ENABLED").message).to eq(described_class::OWNER_ONLY)
        expect(plain(owner).take_over("IMPORT_AI_ENABLED").message).to eq(FeedSettings::Reauth::WRONG)
        expect(plain(owner, password: password).take_over("IMPORT_AI_ENABLED")).to be_ok
      end
    end
  end

  describe "what a save does" do
    it "writes its two rows and one event, and nothing else: no job, no request, no other table" do
      log = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))
      before = tables.except("Setting", "SettingChange", "AdminUser")

      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") do
        plain.save("SYNC_MAX_PAGES", "12")
        confirmed_save("IMPORT_AUTOMATION", "drafts", owner: owner)
        confirmed_save("IMPORT_AUTOMATION_SHOP", "test-shop.myshopify.com", owner: owner)
        confirmed_save("SHOPIFY_ADMIN_PUSH_ENABLED", "true", owner: owner)
        confirmed_save("IMPORT_AI_ENABLED", "true", owner: owner)
      end

      expect(tables.except("Setting", "SettingChange", "AdminUser")).to eq(before)
      expect(Setting.count).to eq(5)
      expect(SettingChange.count).to eq(5)
      expect(enqueued_jobs).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
      events = log.string.lines.map { |line| JSON.parse(line[/\{.*\}/]) }.select { |event| event["event"] == "settings.changed" }
      expect(events.size).to eq(5)
      expect(events.first).to include("key" => "SYNC_MAX_PAGES", "action" => "saved", "admin" => helper.id, "owner_switch" => false, "old_value" => "10", "new_value" => "12")
    end

    it "keeps a personal value in settings only: neither the change nor the event holds it" do
      log = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))

      plain.save("REPORT_TO", "someone@example.com, other@example.com")
      plain.save("MAIL_FROM", "Feed <sender@example.com>")
      confirmed_save("SCRAPER_CONTACT", "contact@example.com", owner: owner)
      plain.clear("REPORT_TO")

      expect(SettingChange.pluck(:values_kept, :old_value, :new_value).uniq).to eq([ [ false, nil, nil ] ])
      expect(log.string).to include("settings.changed")
      expect(log.string).not_to include("someone@example.com", "other@example.com", "sender@example.com", "contact@example.com")
    end

    it "keeps every change: a change is never altered or removed" do
      change = plain.save("SYNC_MAX_PAGES", "12").change

      expect { change.update!(new_value: "1") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { change.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(SettingChange.find(change.id).new_value).to eq("12")
    end
  end

  describe "the only writer" do
    it "is the one way a setting or a change is written: a write elsewhere is refused" do
      expect { Setting.create!(key: "SYNC_MAX_PAGES", value: "3", saved_by: "someone") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { SettingChange.create!(key: "SYNC_MAX_PAGES", action: "saved", changed_by: "someone") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      plain.save("SYNC_MAX_PAGES", "12")
      expect { Setting.sole.update!(value: "13") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { Setting.sole.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(Setting.sole.value).to eq("12")
    end

    # Like the scan of the environment (registry_spec.rb): a write of either
    # table anywhere in the code but FeedSettings::Save fails it.
    it "has no second writer in the code" do
      writes = /\b(?:Setting|SettingChange)\b[^\n]*?\.(?:create|create!|new|update|update!|update_all|update_column|update_columns|upsert|upsert_all|insert|insert!|insert_all|insert_all!|delete|delete_all|delete_by|destroy|destroy!|destroy_all|destroy_by|find_or_create_by|find_or_create_by!|save|save!)\b|(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?(?:settings|setting_changes)\b/i
      files = Rails.root.glob("{app,config,lib,db}/**/*.{rb,rake,erb}")
      found = files.flat_map do |path|
        File.read(path).lines.each_with_index.filter_map do |line, index|
          next if line.lstrip.start_with?("#") || !line.match?(writes)

          "#{path.relative_path_from(Rails.root)}:#{index + 1}"
        end
      end

      expect(found.map { |place| place.split(":").first }.uniq).to eq([ "app/lib/feed_settings/save.rb" ])
    end
  end
end
