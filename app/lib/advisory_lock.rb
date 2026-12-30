# A lock two processes cannot hold at the same time: a session-level
# advisory lock of PostgreSQL. It belongs to the database session, so it is
# gone by itself when the process dies, and it is never waited for.
#
# Each lock is a module of its own, which has its number and says what it
# guards. A number stays as it is: while a new version is deployed, the one
# before it still runs and asks for the same. Every lock of the application,
# those that do not go through this module included; a new one takes the next
# number and a line here (spec/lib/advisory_lock_spec.rb finds each):
#
#   48_211  Synchronization::Lock       one run per supplier
#   48_212  Ai::Budget                  waits; one reservation at a time
#   48_213  Imports::Lock               one run per prepared product
#   48_214  Imports::Automation::Lock   one scheduled run
#   48_215  Reports::Daily::Lock        one delivery of the report
#   48_216  Daily::Lock                 one tick of the daily run
#   48_217  Stock::Storemate::Lock      one upload
#   48_218  Franchises::Lock            waits; takes its lock itself
#   48_219  OlderProducts::Decisions    waits; one save on "Stock sync",
#                                       shared on purpose by TakeInRequests
#                                       and InventoryFiles::Maker
#   48_220  ShopPicturesJob::Lock       one slice of the shop's pictures
#   48_221  ModelComparisonJob::Lock  one slice of the statue comparison
#   48_222  Stock::Storemate::ReadingLock  one reading of StoreMate's API
#   7_607_601  FeedSettings::Save       waits; a lock of one number
module AdvisoryLock
  # Yields true while the lock is held and false when another session holds
  # it, and returns what the block returns.
  def self.hold(namespace, key)
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      acquired = ask(connection, "pg_try_advisory_lock", namespace, key)
      return yield(false) unless acquired

      begin
        yield(true)
      ensure
        ask(connection, "pg_advisory_unlock", namespace, key)
      end
    end
  end

  # Past the query cache, which is on in requests and jobs: it would repeat
  # the last answer without asking PostgreSQL (#178). Franchises::Lock, which
  # waits, asks here too.
  def self.ask(connection, function, namespace, key)
    connection.uncached { connection.select_value("SELECT #{function}(#{namespace.to_i}, #{key.to_i})") }
  end
end
