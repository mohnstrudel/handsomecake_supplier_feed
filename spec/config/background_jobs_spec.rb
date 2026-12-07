require "rails_helper"

# Jobs are stored in PostgreSQL by Solid Queue. Specs record jobs instead of
# running them, so what can be checked here is the configuration itself.
RSpec.describe "Background job configuration" do
  it "is a valid Solid Queue configuration" do
    configuration = SolidQueue::Configuration.new

    expect(configuration).to be_valid, configuration.errors.full_messages.to_sentence
  end

  it "runs one worker whose thread count comes from JOB_THREADS" do
    worker = SolidQueue::Configuration.new.configured_processes.find { |process| process.kind == :worker }

    expect(worker.attributes).to include(queues: "*", threads: 3, processes: 1)
  end

  it "keeps its tables in the application database" do
    expect(SolidQueue::Job.connection_db_config.name).to eq("primary")
    expect(SolidQueue::Job.table_exists?).to be(true)
  end

  it "has room in the database pool for web and job threads" do
    expect(ActiveRecord::Base.connection_pool.size).to be >= 3 + 3 + 2
  end
end
