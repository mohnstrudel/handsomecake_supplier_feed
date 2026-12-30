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
    "Stock::Storemate::Lock" => [ 48_217, 1, ->(&block) { Stock::Storemate::Lock.with_upload_lock(&block) } ],
    "Stock::Storemate::ReadingLock" => [ 48_222, 1, ->(&block) { Stock::Storemate::ReadingLock.hold(&block) } ],
    "ShopPicturesJob::Lock" => [ 48_220, 1, ->(&block) { ShopPicturesJob::Lock.hold(&block) } ]
  }

  # [[namespace, key], …] of the advisory locks this session holds.
  def held
    ActiveRecord::Base.connection.uncached do
      ActiveRecord::Base.connection.select_rows("SELECT classid::int, objid::int FROM pg_locks WHERE locktype = 'advisory' AND granted AND pid = pg_backend_pid()")
    end
  end

  locks.each do |name, (namespace, key, lock)|
    it "is held as #{namespace}, #{key} while the block of #{name} runs, and given back after it" do
      expect(lock.call { |acquired| [ acquired, held ] }).to eq([ true, [ [ namespace, key ] ] ])
      expect(held).to be_empty
    end

    it "is not taken, and #{name} says so, while another session holds it" do
      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{namespace}, #{key})")

        expect(lock.call { |acquired| [ acquired, held ] }).to eq([ false, [] ])
        expect(connection.exec("SELECT pg_advisory_unlock(#{namespace}, #{key})").getvalue(0, 0)).to eq("t")
      end
    end
  end

  # Two locks of one number are one lock: what waits for the first stands
  # still while the second is held.
  describe "the numbers" do
    ruby = Rails.root.glob("{app,lib,config}/**/*.{rb,rake}")
    list = Rails.root.join("app/lib/advisory_lock.rb").read
    # Comments left out: the list itself is one.
    code = ->(file) { file.read.gsub(/^\s*#.*$/, "") }

    it "are each given once, and each is in the list of AdvisoryLock with its owner" do
      given = ruby.flat_map { |file| code.call(file).scan(/^\s*(?:LOCK|NAMESPACE|LOCK_NAMESPACE) = \[?\s*([\d_]+)/).map { |(number)| [ number.delete("_").to_i, file.relative_path_from(Rails.root).to_s ] } }
      listed = list.scan(/^#   ([\d_]+)  (\S+)/).map { |number, owner| [ number.delete("_").to_i, owner ] }

      expect(given.map(&:first).tally.select { |_, times| times > 1 }).to eq({})
      expect(given.map(&:first)).to match_array(listed.map(&:first))
      expect(listed.map(&:last).map(&:constantize)).to all(be_a(Module))
    end

    it "are all of them: whatever takes a lock of the database names a number of the list, its own or the one it shares" do
      takers = ruby.select { |file| code.call(file).match?(/pg_(?:try_)?advisory(?:_xact)?_lock|AdvisoryLock\.(?:hold|ask)/) }.map { |file| file.relative_path_from(Rails.root).to_s }
      expect(takers).to match_array(%w[
        app/jobs/model_comparison_job.rb app/jobs/shop_pictures_job.rb app/lib/advisory_lock.rb app/lib/feed_settings/save.rb app/lib/feed_settings/takeover.rb app/services/ai/budget.rb
        app/services/daily/lock.rb app/services/franchises/lock.rb app/services/imports/automation/lock.rb app/services/imports/lock.rb app/services/inventory_files/maker.rb
        app/services/older_products/decisions.rb app/services/reports/daily/lock.rb app/services/stock/storemate/lock.rb app/services/stock/storemate/reading_lock.rb app/services/synchronization/lock.rb
      ])
      expect(InventoryFiles::Maker::LOCK).to equal(OlderProducts::Decisions::LOCK)
    end
  end

  # A request and a job run with Rails' query cache on (#178).
  it "is asked for and given back in PostgreSQL each time, also with the query cache on" do
    other_session do |connection|
      ActiveRecord::Base.cache do
        connection.exec("SELECT pg_advisory_lock(48299, 1)")
        expect(described_class.hold(48_299, 1) { |acquired| acquired }).to be(false)
        connection.exec("SELECT pg_advisory_unlock(48299, 1)")
        2.times { expect(described_class.hold(48_299, 1) { |acquired| [ acquired, held ] }).to eq([ true, [ [ 48_299, 1 ] ] ]) }
        expect(held).to be_empty
      end
    end
  end

  it "is given back when the block raises" do
    expect { described_class.hold(48_299, 1) { raise "boom" } }.to raise_error("boom")
    expect(held).to be_empty
  end
end
