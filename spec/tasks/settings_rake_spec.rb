require "rails_helper"
require "rake"

# The two tasks of the settings (#76, part 2): settings:clear, the way back
# in when the page cannot be reached, and admin:owner, the only way an
# administrator becomes an owner.
RSpec.describe "rake settings:clear and admin:owner" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before { %w[settings:clear admin:owner].each { |name| Rake::Task[name].reenable } }

  let(:owner) { create_owner(email: "owner@example.com") }

  # A task that aborts where the example does not expect it fails the
  # example: an abort that got through would end the whole run silently.
  def invoke(task, env, aborts = false)
    output = StringIO.new
    original_stdout = $stdout
    $stdout = output
    with_environment(env) { Rake::Task[task].invoke }
    output.string
  rescue SystemExit => e
    raise if aborts

    raise "#{task} aborted: #{e.message}"
  ensure
    $stdout = original_stdout
  end

  def capture_log
    log = StringIO.new
    allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))
    log
  end

  describe "settings:clear" do
    it "removes the page's value, so that Heroku's value holds again, records it, and prints what is in effect" do
      confirmed_save("APP_HOST", "feed.example.com", owner: owner, hosts: "feed.example.com")

      output = nil
      with_environment("APP_HOST" => "app.herokuapp.com") do
        output = invoke("settings:clear", "KEY" => "APP_HOST", "BY" => "operator", "CONFIRM" => "yes")

        expect(FeedSettings.app_hosts).to eq([ "app.herokuapp.com" ])
        expect(FeedSettings.source("APP_HOST")).to eq(:heroku)
      end
      expect(Setting.count).to eq(0)
      expect(SettingChange.order(:id).last).to have_attributes(key: "APP_HOST", action: "cleared", changed_by: "operator", old_value: "feed.example.com",
                                                               new_value: "app.herokuapp.com", note: "bin/rails settings:clear")
      expect(output).to eq("APP_HOST cleared. In effect now: app.herokuapp.com (heroku).\n")
    end

    # Review of #76, fix 5: Heroku may hold what the page held back.
    it "first says, for an owner switch, what would be in effect afterwards and from where, and changes nothing" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") { confirmed_save("IMPORT_AUTOMATION", "off", owner: owner) }
      before = [ Setting.order(:id).map(&:attributes), SettingChange.order(:id).map(&:attributes) ]

      with_environment("IMPORT_AUTOMATION" => "drafts") do
        output = invoke("settings:clear", "KEY" => "IMPORT_AUTOMATION", "BY" => "operator")

        expect(output).to eq("IMPORT_AUTOMATION is an owner switch. Cleared, it would be: drafts (from Heroku). Nothing was changed.\n" \
                             "To clear it: bin/rails settings:clear KEY=IMPORT_AUTOMATION BY=<who> CONFIRM=yes\n")
        expect([ Setting.order(:id).map(&:attributes), SettingChange.order(:id).map(&:attributes) ]).to eq(before)
        expect(FeedSettings.import_automation_stage).to eq("off")

        Rake::Task["settings:clear"].reenable
        output = invoke("settings:clear", "KEY" => "IMPORT_AUTOMATION", "BY" => "operator", "CONFIRM" => "yes")
        expect(output).to eq("IMPORT_AUTOMATION cleared. In effect now: drafts (heroku).\n")
        expect(Setting.count).to eq(0)
      end
    end

    it "shows a personal owner switch as set in the first step, says when there is nothing to clear, and takes CONFIRM=yes only" do
      confirmed_save("SCRAPER_CONTACT", "contact@example.com", owner: owner)

      output = with_environment("SCRAPER_CONTACT" => "other@example.com") { invoke("settings:clear", "KEY" => "SCRAPER_CONTACT", "BY" => "operator") }
      expect(output).to include("Cleared, it would be: set (from Heroku). Nothing was changed.")
      expect(output).not_to include("example.com")
      Rake::Task["settings:clear"].reenable
      output = with_environment("SCRAPER_CONTACT" => nil) { invoke("settings:clear", "KEY" => "SCRAPER_CONTACT", "BY" => "operator") }
      expect(output).to include("Cleared, it would be: not set (from default).")

      Rake::Task["settings:clear"].reenable
      expect { invoke("settings:clear", { "KEY" => "SCRAPER_CONTACT", "BY" => "operator", "CONFIRM" => "y" }, true) }
        .to raise_error(SystemExit).and output(/CONFIRM takes yes or nothing/).to_stderr
      expect(Setting.pluck(:key)).to eq([ "SCRAPER_CONTACT" ])

      Setting.where(key: "SCRAPER_CONTACT").delete_all
      Rake::Task["settings:clear"].reenable
      expect(invoke("settings:clear", "KEY" => "SCRAPER_CONTACT", "BY" => "operator")).to eq("SCRAPER_CONTACT has no value saved on the page: nothing to clear.\n")
    end

    it "only removes: it writes no value, and says when there was none" do
      output = invoke("settings:clear", "KEY" => "sync_max_pages", "BY" => "operator")

      expect(output).to eq("SYNC_MAX_PAGES had no value saved on the page. In effect now: 10 (default).\n")
      expect(Setting.count + SettingChange.count).to eq(0)
    end

    it "shows a personal value as set, never the value, in its output and its log" do
      FeedSettings::Save.new(by: owner).save("REPORT_TO", "someone@example.com")
      log = capture_log

      output = with_environment("REPORT_TO" => "other@example.com") { invoke("settings:clear", "KEY" => "REPORT_TO", "BY" => "operator") }

      expect(output).to eq("REPORT_TO cleared. In effect now: set (heroku).\n")
      expect(log.string).to include("settings.changed")
      expect(log.string + output).not_to include("someone@example.com", "other@example.com")
    end

    it "needs the key and who clears it, and takes no secret and no unknown key" do
      expect { invoke("settings:clear", { "KEY" => "APP_HOST" }, true) }.to raise_error(SystemExit).and output(/Name the setting and who clears it/).to_stderr
      Rake::Task["settings:clear"].reenable
      expect { invoke("settings:clear", { "KEY" => "SMTP_PASSWORD", "BY" => "operator" }, true) }.to raise_error(SystemExit).and output(/not a setting the page takes/).to_stderr
      expect(SettingChange.count).to eq(0)
    end

    it "keeps the shop's domain where the app wrote to the shop" do
      with_environment("SHOPIFY_SHOP_DOMAIN" => "test-shop.myshopify.com") { confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner) }
      create(:prepared_product).create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "created", linked_by: "owner@example.com")

      with_environment("SHOPIFY_SHOP_DOMAIN" => "other-shop.myshopify.com") do
        expect { invoke("settings:clear", { "KEY" => "SHOPIFY_SHOP_DOMAIN", "BY" => "operator" }, true) }
          .to raise_error(SystemExit).and output(/would not be cleared: Another shop is a migration/).to_stderr
        Rake::Task["settings:clear"].reenable
        expect { invoke("settings:clear", { "KEY" => "SHOPIFY_SHOP_DOMAIN", "BY" => "operator", "CONFIRM" => "yes" }, true) }
          .to raise_error(SystemExit).and output(/was not cleared: Another shop is a migration/).to_stderr
      end
      expect(Setting.pluck(:value)).to eq([ "test-shop.myshopify.com" ])
    end
  end

  describe "admin:owner" do
    it "marks an existing administrator as owner, logs it by ID, and takes the mark away with REVOKE=yes" do
      admin = create(:admin_user, email: "admin@example.com")
      log = capture_log

      expect(invoke("admin:owner", "EMAIL" => " Admin@Example.com ")).to eq("admin@example.com is an owner now. Owners: 1.\n")
      expect(admin.reload.owner).to be(true)

      Rake::Task["admin:owner"].reenable
      expect(invoke("admin:owner", "EMAIL" => "admin@example.com", "REVOKE" => "yes")).to eq("admin@example.com is no owner now. Owners: 0.\n")
      expect(admin.reload.owner).to be(false)
      expect(log.string.scan(/\{.*\}/).map { |line| JSON.parse(line) }).to eq([ { "event" => "admin.owner", "admin" => admin.id, "owner" => true },
                                                                             { "event" => "admin.owner", "admin" => admin.id, "owner" => false } ])
      expect(log.string).not_to include("admin@example.com")
    end

    it "marks nobody without an address, for an unknown address, or with another REVOKE" do
      create(:admin_user, email: "admin@example.com")

      expect { invoke("admin:owner", {}, true) }.to raise_error(SystemExit).and output(/Name the administrator/).to_stderr
      Rake::Task["admin:owner"].reenable
      expect { invoke("admin:owner", { "EMAIL" => "nobody@example.com" }, true) }.to raise_error(SystemExit).and output(/No administrator has that address/).to_stderr
      Rake::Task["admin:owner"].reenable
      expect { invoke("admin:owner", { "EMAIL" => "admin@example.com", "REVOKE" => "no" }, true) }.to raise_error(SystemExit).and output(/REVOKE takes yes/).to_stderr
      expect(AdminUser.where(owner: true).count).to eq(0)
    end
  end

  describe "who else marks an owner or writes a setting" do
    it "is nobody: the seed creates the first administrator, marks no owner and writes no setting" do
      with_environment("ADMIN_EMAIL" => "first@example.com", "ADMIN_PASSWORD" => "correct-horse-battery-staple", "IMPORT_AUTOMATION" => "drafts",
                       "SHOPIFY_ADMIN_PUSH_ENABLED" => "true") do
        load Rails.root.join("db/seeds.rb")
      end

      expect(AdminUser.find_by(email: "first@example.com")).to have_attributes(owner: false)
      expect(AdminUser.where(owner: true).count).to eq(0)
      expect(Setting.count + SettingChange.count).to eq(0)
    end

    it "is no migration, seed or task but admin:owner: no other code sets the mark" do
      files = Rails.root.glob("{app,config,lib,db}/**/*.{rb,rake,erb}").reject { |path| path.to_s.end_with?("db/schema.rb") }
      writes = /\.owner\s*=(?!=)|\bupdate(?:_column|_columns|_all|_attribute|!)?\(\s*(?:[^)]*[\s,(])?:?owner\b|\b(?:create|new|insert_all|upsert_all)!?\([^)]*\bowner:|SET\s+owner\b/i
      setters = files.select { |path| File.read(path).match?(writes) }.map { |path| path.relative_path_from(Rails.root).to_s }

      expect(setters).to eq([ "lib/tasks/settings.rake" ])
      expect("admin.update_column(:owner, true)").to match(writes)
      expect("AdminUser.update_all(owner: true)").to match(writes)
      expect("AdminUser.where(owner: true).count").not_to match(writes)
    end
  end
end
