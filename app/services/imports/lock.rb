module Imports
  # One process at a time works on a prepared product: a manual run and an
  # automatic run can never prepare, and later push, the same product side
  # by side. A session-level advisory lock, as for the supplier
  # synchronisation: it is gone by itself when the process dies.
  module Lock
    NAMESPACE = 48_213

    module_function

    # Yields true when the lock was obtained, false when another process holds it.
    def with_prepared_product(prepared)
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        acquired = connection.select_value("SELECT pg_try_advisory_lock(#{NAMESPACE}, #{prepared.id.to_i})")
        return yield(false) unless acquired

        begin
          yield(true)
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{NAMESPACE}, #{prepared.id.to_i})")
        end
      end
    end
  end
end
