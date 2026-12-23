module Stock
  module Storemate
    # One upload, confirmation or discarding at a time: a PostgreSQL
    # session-level advisory lock, as for the supplier synchronisation. It is
    # gone by itself when the process dies.
    module Lock
      NAMESPACE = 48_217
      KEY = 1

      module_function

      # Yields true when the lock was obtained, false when another request holds it.
      def with_upload_lock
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
