require "rails_helper"

# Each lock is asked through its own module. What it holds is read from
# PostgreSQL: during a deploy the old version and the new one run side by
# side and exclude each other only while the numbers stay the same.
RSpec.describe AdvisoryLock do
  row = Struct.new(:id)
  locks = {
    "Synchronization::Lock" => [ 48_211, 5, ->(&block) { Synchronization::Lock.with_supplier_lock(row.new(5), &block) } ],
    "Imports::Lock" => [ 48_213, 77, ->(&block) { Imports::Lock.with_prepared_product(row.new(77), &block) } ],
    "Imports::Automation::Lock" => [ 48_214, 1, ->(&block) { Imports::Automation::Lock.with_run_lock(&block) } ],
    "Reports::Daily::Lock" => [ 48_215, 1, ->(&block) { Reports::Daily::Lock.with_lock(&block) } ],
    "Daily::Lock" => [ 48_216, 1, ->(&block) { Daily::Lock.with_lock(&block) } ],
    "Stock::Storemate::Lock" => [ 48_217, 1, ->(&block) { Stock::Storemate::Lock.with_upload_lock(&block) } ]
  }

  # [[namespace, key], …] of the advisory locks this session holds.
  def held
    ActiveRecord::Base.connection.uncached do
      ActiveRecord::Base.connection.select_rows("SELECT classid::int, objid::int FROM pg_locks WHERE locktype = 'advisory' AND granted AND pid = pg_backend_pid()")
    end
  end

  def another_session
    connection = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { |c| { dbname: c[:database], host: c[:host], port: c[:port], user: c[:username], password: c[:password] }.compact })
    yield connection
  ensure
    connection&.close
  end

  locks.each do |name, (namespace, key, lock)|
    it "is held as #{namespace}, #{key} while the block of #{name} runs, and given back after it" do
      expect(lock.call { |acquired| [ acquired, held ] }).to eq([ true, [ [ namespace, key ] ] ])
      expect(held).to be_empty
    end

    it "is not taken, and #{name} says so, while another session holds it" do
      another_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{namespace}, #{key})")

        expect(lock.call { |acquired| [ acquired, held ] }).to eq([ false, [] ])
        expect(connection.exec("SELECT pg_advisory_unlock(#{namespace}, #{key})").getvalue(0, 0)).to eq("t")
      end
    end
  end

  it "is given back when the block raises" do
    expect { described_class.hold(48_299, 1) { raise "boom" } }.to raise_error("boom")
    expect(held).to be_empty
  end
end
