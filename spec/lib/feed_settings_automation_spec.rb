require "rails_helper"

# The settings of the scheduled run of the import: the owner's release, and
# the numbers that bound a run.
RSpec.describe FeedSettings do
  describe "the stage of the scheduled run" do
    it "is off unless the owner set one" do
      expect(described_class.import_automation_stage).to eq("off")
      expect(described_class.import_automation_unknown).to be_nil
    end

    it "is dry_run when the owner set it, whatever the case and spacing" do
      with_env("IMPORT_AUTOMATION" => " Dry_Run ") do
        expect(described_class.import_automation_stage).to eq("dry_run")
        expect(described_class.import_automation_unknown).to be_nil
      end
      with_env("IMPORT_AUTOMATION" => "off") { expect(described_class.import_automation_stage).to eq("off") }
    end

    it "counts anything that is not a stage of this version as off, the stages of later versions included, and keeps the value to say so" do
      %w[drafts activate on true dry-run].each do |value|
        with_env("IMPORT_AUTOMATION" => value) do
          expect(described_class.import_automation_stage).to eq("off")
          expect(described_class.import_automation_unknown).to eq(value)
        end
      end
      with_env("IMPORT_AUTOMATION" => "x" * 100) { expect(described_class.import_automation_unknown.size).to eq(40) }
    end
  end

  describe "the start date" do
    it "is missing unless it is a date" do
      expect(described_class.import_automation_since).to be_nil
      [ "yesterday", "2026-13-01", "2026-02-30", "10.12.2026", "2026-12-10T08:00" ].each do |value|
        with_env("IMPORT_AUTOMATION_SINCE" => value) { expect(described_class.import_automation_since).to be_nil }
      end
    end

    it "is the day that was given" do
      with_env("IMPORT_AUTOMATION_SINCE" => " 2026-12-10 ") { expect(described_class.import_automation_since).to eq(Date.new(2026, 12, 10)) }
    end
  end

  it "bounds a run: ten products, forty minutes, a dry run a day by default" do
    expect(described_class.import_automation_limit).to eq(10)
    expect(described_class.import_automation_max_runtime_seconds).to eq(2400)
    expect(described_class.import_automation_dry_run_after_hours).to eq(24)
  end

  it "keeps the bounds within reason" do
    with_env("IMPORT_AUTOMATION_LIMIT" => "0", "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "10", "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "0") do
      expect(described_class.import_automation_limit).to eq(1)
      expect(described_class.import_automation_max_runtime_seconds).to eq(60)
      expect(described_class.import_automation_dry_run_after_hours).to eq(1)
    end
    with_env("IMPORT_AUTOMATION_LIMIT" => "5000", "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "7200", "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "1000") do
      expect(described_class.import_automation_limit).to eq(100)
      expect(described_class.import_automation_max_runtime_seconds).to eq(3300)
      expect(described_class.import_automation_dry_run_after_hours).to eq(336)
    end
    with_env("IMPORT_AUTOMATION_LIMIT" => "many") { expect(described_class.import_automation_limit).to eq(10) }
  end
end
