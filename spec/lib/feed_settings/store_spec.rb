require "rails_helper"

# How the saved settings are read (FeedSettings::Store): once a web request,
# fresh everywhere else, and one set for a bounded piece of work.
RSpec.describe FeedSettings::Store do
  it "asks the database at every read outside a request, so that a run sees a change at its next read" do
    save_setting("SYNC_MAX_PAGES", "4")

    queries = settings_queries do
      expect(FeedSettings.sync_max_pages).to eq(4)
      save_setting("SYNC_MAX_PAGES", "5")
      expect(FeedSettings.sync_max_pages).to eq(5)
    end

    expect(queries.grep(/\ASELECT/).size).to be >= 2
  end

  it "takes one set within a snapshot, and lets it go with the block" do
    save_setting("SYNC_MAX_PAGES", "4")

    queries = settings_queries do
      FeedSettings.with_snapshot do
        expect([ FeedSettings.sync_max_pages, FeedSettings.sync_extra_pages, FeedSettings.sync_max_pages ]).to eq([ 4, 1, 4 ])
        Setting.where(key: "SYNC_MAX_PAGES").update_all(value: "5")
        expect(FeedSettings.sync_max_pages).to eq(4)
      end
    end

    expect(queries.grep(/\ASELECT/).size).to eq(1)
    expect(FeedSettings::Current.memo).to be_nil
    expect(FeedSettings.sync_max_pages).to eq(5)
  end

  # A write by another process, which does not clear this connection's
  # query cache as a write through Active Record would.
  def saved_elsewhere(key, value)
    Setting.connection.raw_connection.exec_params("UPDATE settings SET value = $1 WHERE key = $2", [ value, key ])
  end

  it "reads past the query cache, which a job runs with: a value saved by another process holds at the next read" do
    save_setting("SYNC_MAX_PAGES", "4")

    ActiveRecord::Base.cache do
      expect(FeedSettings.sync_max_pages).to eq(4)
      saved_elsewhere("SYNC_MAX_PAGES", "6")
      expect(FeedSettings.sync_max_pages).to eq(6)

      FeedSettings.with_snapshot do
        expect(FeedSettings.sync_max_pages).to eq(6)
        saved_elsewhere("SYNC_MAX_PAGES", "7")
        expect(FeedSettings.sync_max_pages).to eq(6)
      end
      FeedSettings.with_snapshot { expect(FeedSettings.sync_max_pages).to eq(7) }
    end
  end

  it "keeps no set in a job: a job reads fresh" do
    stub_const("SettingsReadingJob", Class.new(ApplicationJob) do
      def perform(values) = values << FeedSettings.sync_max_pages
    end)
    values = []
    save_setting("SYNC_MAX_PAGES", "4")

    Rails.application.executor.wrap do
      SettingsReadingJob.perform_now(values)
      Setting.where(key: "SYNC_MAX_PAGES").update_all(value: "6")
      SettingsReadingJob.perform_now(values)
    end

    expect(values).to eq([ 4, 6 ])
  end
end

RSpec.describe "Settings in a web request", type: :request do
  before { sign_in_admin }

  it "loads the saved settings once a request, however often it reads them" do
    save_setting("BUSINESS_TIME_ZONE", "Europe/Berlin")

    queries = settings_queries { get "/admin/import_runs" }

    expect(response).to have_http_status(:ok)
    expect(queries.grep(/\ASELECT/).size).to eq(1)
    expect(FeedSettings::Current.memo).to be_nil
  end

  it "loads them again for the next request" do
    get "/admin/settings"
    save_setting("SYNC_MAX_PAGES", "4")

    get "/admin/settings"

    expect(Nokogiri::HTML(response.body).at_css("#setting-SYNC_MAX_PAGES").text.squish).to include("4 from page")
  end
end
