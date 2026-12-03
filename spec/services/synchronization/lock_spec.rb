require "rails_helper"

# Concurrent synchronisation protection. A second database session plays the
# part of another dyno that is already synchronising the supplier.
RSpec.describe Synchronization::Lock do
  let!(:supplier) { create(:fnc_supplier) }

  def other_session
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect(
      { dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact
    )
    yield connection
  ensure
    connection&.close
  end

  def hold_lock(connection, target = supplier)
    connection.exec("SELECT pg_advisory_lock(#{described_class::NAMESPACE}, #{target.id})")
  end

  it "grants the lock when nobody holds it and releases it afterwards" do
    first = described_class.with_supplier_lock(supplier) { |acquired| acquired }
    second = described_class.with_supplier_lock(supplier) { |acquired| acquired }

    expect([ first, second ]).to eq([ true, true ])
  end

  it "does not grant the lock while another session holds it" do
    other_session do |connection|
      hold_lock(connection)

      expect(described_class.with_supplier_lock(supplier) { |acquired| acquired }).to be(false)
    end
  end

  it "grants the lock again once the other session is gone, as after a killed dyno" do
    other_session { |connection| hold_lock(connection) }

    expect(described_class.with_supplier_lock(supplier) { |acquired| acquired }).to be(true)
  end

  it "releases the lock when the block raises" do
    expect { described_class.with_supplier_lock(supplier) { raise "boom" } }.to raise_error("boom")

    other_session do |connection|
      free = connection.exec("SELECT pg_try_advisory_lock(#{described_class::NAMESPACE}, #{supplier.id})").getvalue(0, 0)
      expect(free).to eq("t")
    end
  end

  it "locks each supplier separately" do
    other = create(:supplier)
    other_session do |connection|
      hold_lock(connection, other)

      expect(described_class.with_supplier_lock(supplier) { |acquired| acquired }).to be(true)
      expect(described_class.with_supplier_lock(other) { |acquired| acquired }).to be(false)
    end
  end

  describe "a run started while another is in progress" do
    before do
      stub_fnc_robots
      stub_fnc_catalog_pages([ %w[messmer] ])
      stub_fnc_product("messmer")
    end

    it "is recorded as skipped and does not contact the supplier" do
      other_session do |connection|
        hold_lock(connection)
        run = Synchronization::Runner.new(supplier, trigger: "scheduler").call

        expect(run).to have_attributes(status: "skipped", trigger: "scheduler", requests_count: 0, products_discovered: 0, duration_ms: 0)
        expect(run.error_summary.sole).to include("scope" => "lock")
        expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
        expect(supplier.products).to be_empty
        expect(supplier.reload.checkpoint).to be_blank
      end
    end

    it "does not disturb the run that is in progress" do
      running = create(:sync_run, supplier: supplier, status: "running", started_at: 1.minute.ago, finished_at: nil, duration_ms: nil)
      other_session do |connection|
        hold_lock(connection)
        Synchronization::Runner.new(supplier, trigger: "scheduler").call
      end

      expect(running.reload.status).to eq("running")
    end

    it "runs normally once the first run has finished" do
      other_session do |connection|
        hold_lock(connection)
        Synchronization::Runner.new(supplier, trigger: "scheduler").call
      end
      run = Synchronization::Runner.new(supplier, trigger: "scheduler").call

      expect(run).to have_attributes(status: "succeeded", products_created: 1)
      expect(supplier.sync_runs.pluck(:status)).to contain_exactly("skipped", "succeeded")
    end
  end
end
