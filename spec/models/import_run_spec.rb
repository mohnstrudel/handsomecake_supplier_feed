require "rails_helper"

# The record of a scheduled run of the import.
RSpec.describe ImportRun do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  def running = described_class.create!(stage: "dry_run", status: "running", trigger: "scheduler", started_at: now, batch_limit: 10)

  it "keeps counts by kind and the sentences a run says" do
    run = running
    run.bump(:listings_new)
    run.bump("listings_new", 2)
    run.bump(:dry_runs_create)
    run.bump(:dry_runs_blocked, 2)
    run.note("no_start_date", "IMPORT_AUTOMATION_SINCE is not set.")
    run.save!

    expect(run.reload.counts).to eq("listings_new" => 3, "dry_runs_create" => 1, "dry_runs_blocked" => 2)
    expect(run.number(:listings_new)).to eq(3)
    expect(run.number(:steps_run)).to eq(0)
    expect(run.dry_runs).to eq(3)
    expect(run.notes).to eq([ { "code" => "no_start_date", "detail" => "IMPORT_AUTOMATION_SINCE is not set." } ])
    expect { run.bump(:prompts) }.to raise_error(ArgumentError, /unknown count prompts/)
  end

  it "is added running and finished once: a finished run is never changed" do
    run = running
    run.bump(:steps_run, 4)
    run.update!(status: "done", finished_at: now + 12.seconds)

    expect(run.duration).to eq(12.seconds)
    expect { run.update!(status: "failed") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(run.reload).to have_attributes(status: "done", counts: { "steps_run" => 4 })
  end

  it "is what the database allows: a stage of this version, a known status, an end exactly when it ended" do
    id = running.id
    refused = lambda do |changes, constraint|
      run = described_class.find(id)
      expect { described_class.transaction(requires_new: true) { run.update_columns(changes) } }.to raise_error(ActiveRecord::StatementInvalid, /#{constraint}/)
    end

    # drafts is a stage since #28, activate since #29; nothing else is.
    refused.call({ stage: "publish" }, "import_runs_stage_known")
    refused.call({ status: "done" }, "import_runs_finished_once_ended")
    refused.call({ status: "maybe", finished_at: now }, "import_runs_status_known")
    refused.call({ counts: [] }, "import_runs_record_shapes")
    expect(described_class.new(stage: "off", status: "running", trigger: "cron", started_at: now, batch_limit: 0)).not_to be_valid
  end

  it "lists the latest first" do
    older = described_class.create!(stage: "dry_run", status: "done", trigger: "cli", started_at: now - 1.hour, finished_at: now - 1.hour, batch_limit: 10)
    newer = described_class.create!(stage: "dry_run", status: "skipped", trigger: "scheduler", started_at: now, finished_at: now, batch_limit: 10)

    expect(described_class.recent).to eq([ newer, older ])
  end
end
