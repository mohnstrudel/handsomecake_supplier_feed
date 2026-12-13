module Reports
  module Daily
    # One delivery of the daily report at a time: a PostgreSQL session-level
    # advisory lock with a namespace of its own, as for the scheduled run of
    # the import. It belongs to the database session, so a process that is
    # stopped can never leave it taken.
    module Lock
      NAMESPACE = 48_215
      KEY = 1

      module_function

      # Yields true when the lock was obtained, false when another delivery holds it.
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
end
