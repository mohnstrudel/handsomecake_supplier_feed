module Imports
  module Automation
    # One scheduled run at a time: a PostgreSQL session-level advisory lock,
    # as for the supplier synchronisation. It belongs to the database
    # session, so a run whose dyno is stopped can never leave it taken.
    module Lock
      NAMESPACE = 48_214
      KEY = 1

      module_function

      # Yields true when the lock was obtained, false when another run holds it.
      def with_run_lock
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
