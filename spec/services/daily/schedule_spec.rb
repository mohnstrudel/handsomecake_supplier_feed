require "rails_helper"

# The schedule is local: the jobs of a business day are due from times on the
# shop's clock, worked out for each day from REPORT_TIME, summer and winter.
RSpec.describe Daily::Schedule do
  let(:berlin) { ActiveSupport::TimeZone["Europe/Berlin"] }

  def times(schedule) = described_class::JOBS.to_h { |job| [ job, schedule.due_at(job).utc ] }

  it "sends the report at 06:30 in Berlin all year: 05:30 UTC in winter, 04:30 UTC in summer" do
    winter = described_class.new(now: Time.utc(2027, 1, 15, 12), zone: berlin, report_time: "06:30")
    summer = described_class.new(now: Time.utc(2027, 7, 15, 12), zone: berlin, report_time: "06:30")

    expect(times(winter)).to eq(
      "stock_listings" => Time.utc(2027, 1, 15, 2, 30), "listings" => Time.utc(2027, 1, 15, 2, 30),
      "shop_stock" => Time.utc(2027, 1, 15, 4, 30), "report" => Time.utc(2027, 1, 15, 5, 30)
    )
    expect(times(summer)).to eq(
      "stock_listings" => Time.utc(2027, 7, 15, 1, 30), "listings" => Time.utc(2027, 7, 15, 1, 30),
      "shop_stock" => Time.utc(2027, 7, 15, 3, 30), "report" => Time.utc(2027, 7, 15, 4, 30)
    )
    expect(winter.due_at("report").in_time_zone(berlin).strftime("%H:%M %Z")).to eq("06:30 CET")
    expect(summer.due_at("report").in_time_zone(berlin).strftime("%H:%M %Z")).to eq("06:30 CEST")
  end

  it "keeps the local times on the day the clock goes forward (last Sunday of March)" do
    sunday = described_class.new(now: Time.utc(2027, 3, 28, 12), zone: berlin, report_time: "06:30")

    # 02:00 CET became 03:00 CEST: the listings at 03:30 CEST, the report at 06:30 CEST.
    expect(times(sunday)).to eq(
      "stock_listings" => Time.utc(2027, 3, 28, 1, 30), "listings" => Time.utc(2027, 3, 28, 1, 30),
      "shop_stock" => Time.utc(2027, 3, 28, 3, 30), "report" => Time.utc(2027, 3, 28, 4, 30)
    )
    expect(described_class.new(now: Time.utc(2027, 3, 27, 12), zone: berlin, report_time: "06:30").due_at("report").utc).to eq(Time.utc(2027, 3, 27, 5, 30))

    # A time in the hour that does not exist is the same time an hour later, on the same day.
    early = described_class.new(now: Time.utc(2027, 3, 28, 12), zone: berlin, report_time: "05:30")
    expect(early.due_at("listings").in_time_zone(berlin).strftime("%d.%m. %H:%M %Z")).to eq("28.03. 03:30 CEST")
    expect(early.due_at("report").in_time_zone(berlin).strftime("%d.%m. %H:%M %Z")).to eq("28.03. 05:30 CEST")
  end

  it "keeps the local times on the day the clock goes back (last Sunday of October)" do
    sunday = described_class.new(now: Time.utc(2027, 10, 31, 12), zone: berlin, report_time: "06:30")

    # 03:00 CEST became 02:00 CET: the listings at 03:30 CET, the report at 06:30 CET.
    expect(times(sunday)).to eq(
      "stock_listings" => Time.utc(2027, 10, 31, 2, 30), "listings" => Time.utc(2027, 10, 31, 2, 30),
      "shop_stock" => Time.utc(2027, 10, 31, 4, 30), "report" => Time.utc(2027, 10, 31, 5, 30)
    )
    expect(described_class.new(now: Time.utc(2027, 10, 30, 12), zone: berlin, report_time: "06:30").due_at("report").utc).to eq(Time.utc(2027, 10, 30, 4, 30))

    # A time in the hour that comes twice is the first of the two.
    early = described_class.new(now: Time.utc(2027, 10, 31, 12), zone: berlin, report_time: "05:30")
    expect(early.due_at("listings").utc).to eq(Time.utc(2027, 10, 31, 0, 30))
    expect(early.due_at("listings").in_time_zone(berlin).strftime("%d.%m. %H:%M %Z")).to eq("31.10. 02:30 CEST")
  end

  it "works in another zone, one with a half-hour offset included" do
    new_york = described_class.new(now: Time.utc(2027, 1, 15, 15), zone: ActiveSupport::TimeZone["America/New_York"], report_time: "06:30")
    expect(new_york.due_at("report").utc).to eq(Time.utc(2027, 1, 15, 11, 30))
    expect(described_class.new(now: Time.utc(2027, 7, 15, 15), zone: ActiveSupport::TimeZone["America/New_York"], report_time: "06:30").due_at("report").utc)
      .to eq(Time.utc(2027, 7, 15, 10, 30))

    # India, UTC+05:30: the business day of 10 January begins at 18:30 UTC on the 9th.
    kolkata = described_class.new(now: Time.utc(2027, 1, 9, 22, 0), zone: ActiveSupport::TimeZone["Asia/Kolkata"], report_time: "06:30")
    expect(kolkata.day).to eq(Date.new(2027, 1, 10))
    expect(times(kolkata)).to eq(
      "stock_listings" => Time.utc(2027, 1, 9, 22, 0), "listings" => Time.utc(2027, 1, 9, 22, 0),
      "shop_stock" => Time.utc(2027, 1, 10, 0, 0), "report" => Time.utc(2027, 1, 10, 1, 0)
    )
    expect(kolkata.due).to eq(%w[stock_listings listings])

    # Newfoundland, UTC-03:30 in winter and -02:30 in summer.
    st_johns = ActiveSupport::TimeZone["America/St_Johns"]
    expect(described_class.new(now: Time.utc(2027, 1, 15, 15), zone: st_johns, report_time: "06:30").due_at("report").utc).to eq(Time.utc(2027, 1, 15, 10, 0))
    expect(described_class.new(now: Time.utc(2027, 7, 15, 15), zone: st_johns, report_time: "06:30").due_at("report").utc).to eq(Time.utc(2027, 7, 15, 9, 0))
  end

  it "has nothing due before the first time, and each job from its own time on" do
    due_at = ->(local) { described_class.new(now: berlin.parse("2027-01-15 #{local}"), zone: berlin, report_time: "06:30").due }

    expect(due_at.call("00:00")).to eq([])
    expect(due_at.call("03:29:59")).to eq([])
    expect(due_at.call("03:30")).to eq(%w[stock_listings listings])
    expect(due_at.call("05:29")).to eq(%w[stock_listings listings])
    expect(due_at.call("05:30")).to eq(%w[stock_listings listings shop_stock])
    expect(due_at.call("06:29:59")).to eq(%w[stock_listings listings shop_stock])
    expect(due_at.call("06:30")).to eq(%w[stock_listings listings shop_stock report])
    expect(due_at.call("23:59:59")).to eq(%w[stock_listings listings shop_stock report])
  end

  it "takes the business day around midnight from the shop's clock, not from UTC" do
    # 00:30 in Berlin on 14 December is 23:30 UTC on the 13th: a new business day, nothing due yet.
    after_midnight = described_class.new(now: Time.utc(2026, 12, 13, 23, 30), zone: berlin, report_time: "06:30")
    expect(after_midnight.day).to eq(Date.new(2026, 12, 14))
    expect(after_midnight.due).to eq([])
    expect(after_midnight.due_at("listings").utc).to eq(Time.utc(2026, 12, 14, 2, 30))

    # 23:59 in Berlin is still the 13th, with every job due.
    before_midnight = described_class.new(now: Time.utc(2026, 12, 13, 22, 59), zone: berlin, report_time: "06:30")
    expect(before_midnight.day).to eq(Date.new(2026, 12, 13))
    expect(before_midnight.due).to eq(described_class::JOBS)
  end

  it "reads the zone and REPORT_TIME from the settings, and takes a day instead of a moment" do
    travel_to(Time.utc(2027, 1, 15, 3, 0)) do
      with_env("BUSINESS_TIME_ZONE" => "Asia/Kolkata", "REPORT_TIME" => "09:00") do
        schedule = described_class.new
        expect(schedule.zone.tzinfo.name).to eq("Asia/Kolkata")
        expect(schedule.due_at("report").utc).to eq(Time.utc(2027, 1, 15, 3, 30))
        expect(schedule.due).to eq(%w[stock_listings listings shop_stock])
      end
    end

    expect(described_class.new(day: Date.new(2027, 3, 28), zone: berlin, report_time: "06:30").due_at("report").utc).to eq(Time.utc(2027, 3, 28, 4, 30))
  end

  # REPORT_TIME begins at 03:00 so that the jobs three hours before the report
  # stay on its day, also on the days the clock changes.
  describe "the bound on REPORT_TIME" do
    def minutes(time) = time.split(":").then { |hours, minutes| (hours.to_i * 60) + minutes.to_i }

    it "leaves room for the earliest job before the earliest report" do
      expect(described_class::MINUTES_BEFORE_REPORT.values.max).to be <= minutes(FeedSettings::REPORT_TIME_EARLIEST)
    end

    it "keeps every job on the report's business day, whatever the zone and the day" do
      zones = %w[Europe/Berlin America/New_York Asia/Kolkata America/St_Johns Pacific/Chatham Australia/Lord_Howe UTC].map { |name| ActiveSupport::TimeZone[name] }
      days = [ Date.new(2027, 1, 15), Date.new(2027, 3, 14), Date.new(2027, 3, 28), Date.new(2027, 4, 4), Date.new(2027, 9, 26), Date.new(2027, 10, 31), Date.new(2027, 11, 7) ]

      zones.product(days, [ FeedSettings::REPORT_TIME_EARLIEST, "03:30", "06:30", "23:59" ]).each do |zone, day, report_time|
        schedule = described_class.new(day: day, zone: zone, report_time: report_time)
        described_class::JOBS.each do |job|
          expect(schedule.due_at(job).in_time_zone(zone).to_date).to eq(day), "#{job} of #{day} in #{zone.name} at #{report_time}"
        end
        expect(schedule.due_at("report")).to be >= schedule.due_at("shop_stock")
        expect(schedule.due_at("shop_stock")).to be >= schedule.due_at("listings")
      end
    end

    it "counts a time before 03:00 as 06:30, so that no job falls on the day before" do
      with_env("REPORT_TIME" => "02:59") { expect(FeedSettings.report_time).to eq("06:30") }
      with_env("REPORT_TIME" => "03:00") { expect(FeedSettings.report_time).to eq("03:00") }

      with_env("REPORT_TIME" => "03:00") do
        schedule = described_class.new(now: Time.utc(2027, 3, 28, 12), zone: berlin)
        expect(schedule.due_at("listings").in_time_zone(berlin).strftime("%d.%m. %H:%M")).to eq("28.03. 00:00")
      end
    end
  end
end
