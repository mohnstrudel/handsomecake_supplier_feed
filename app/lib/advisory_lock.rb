# A lock two processes cannot hold at the same time: a session-level
# advisory lock of PostgreSQL. It belongs to the database session, so it is
# gone by itself when the process dies, and it is never waited for.
#
# Each lock is a module of its own, which has its number and says what it
# guards: Synchronization::Lock, Imports::Lock, Imports::Automation::Lock,
# Reports::Daily::Lock, Daily::Lock, Stock::Storemate::Lock,
# ShopPicturesJob::Lock. A number stays as it is: while a new version is
# deployed, the one before it still runs and asks for the same. Franchises::Lock waits and takes its lock itself.
module AdvisoryLock
  # Yields true while the lock is held and false when another session holds
  # it, and returns what the block returns.
  def self.hold(namespace, key)
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      acquired = connection.select_value("SELECT pg_try_advisory_lock(#{namespace.to_i}, #{key.to_i})")
      return yield(false) unless acquired

      begin
        yield(true)
      ensure
        connection.select_value("SELECT pg_advisory_unlock(#{namespace.to_i}, #{key.to_i})")
      end
    end
  end
end
