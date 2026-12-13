module Daily
  # One tick of the daily run at a time: a PostgreSQL session-level advisory
  # lock, as the synchronisation, the scheduled run of the import and the
  # daily report have theirs. A tick that finds it taken does nothing.
  module Lock
    NAMESPACE = 48_216
    KEY = 1

    module_function

    # Yields true while the lock is held, false when another tick holds it.
    def with_lock
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        acquired = connection.select_value("SELECT pg_try_advisory_lock(#{NAMESPACE}, #{KEY})")
        return yield(false) unless acquired

        begin
          yield(true)
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{NAMESPACE}, #{KEY})")
        end
      end
    end
  end
end
