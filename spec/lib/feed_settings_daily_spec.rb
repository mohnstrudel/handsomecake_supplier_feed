require "rails_helper"

# The settings of the daily run: the report's local time, and the time the
# supplier reads of one tick may take.
RSpec.describe FeedSettings do
  describe "REPORT_TIME" do
    it "is 06:30 unless set" do
      expect(described_class.report_time).to eq("06:30")
      expect(described_class.report_time_invalid).to be_nil
    end

    it "is the local time that was given, from 03:00 to 23:30" do
      { "03:00" => "03:00", " 07:15 " => "07:15", "7:05" => "07:05", "23:30" => "23:30", "06:30" => "06:30" }.each do |value, time|
        with_env("REPORT_TIME" => value) do
          expect(described_class.report_time).to eq(time)
          expect(described_class.report_time_invalid).to be_nil
        end
      end
    end

    it "counts anything else as 06:30, and keeps the value to say so" do
      # 23:31 and later: the entry at :30 has no tick left on that day.
      [ "02:59", "00:30", "23:31", "23:59", "24:00", "06:60", "6.30", "0630", "06:30:00", "half past six", "-1:00" ].each do |value|
        with_env("REPORT_TIME" => value) do
          expect(described_class.report_time).to eq("06:30")
          expect(described_class.report_time_invalid).to eq(value)
        end
      end
      with_env("REPORT_TIME" => "x" * 100) { expect(described_class.report_time_invalid.size).to eq(20) }
    end
  end

  describe "DAILY_MAX_RUNTIME_SECONDS" do
    it "is 1500 seconds unless set, and from 60 to 3000" do
      expect(described_class.daily_max_runtime_seconds).to eq(1500)
      { "900" => 900, "30" => 60, "0" => 60, "9999" => 3000, "25 minutes" => 1500 }.each do |value, seconds|
        with_env("DAILY_MAX_RUNTIME_SECONDS" => value) { expect(described_class.daily_max_runtime_seconds).to eq(seconds) }
      end
    end
  end
end
