module Synchronization
  # One synchronisation per supplier at a time, enforced by a PostgreSQL
  # session-level advisory lock. The lock belongs to the database session, so
  # it disappears by itself if the dyno is killed mid-run: an interrupted run
  # can never leave a supplier locked.
  module Lock
    NAMESPACE = 48_211

    module_function

    # Yields true when the lock was obtained, false when another process holds it.
    def with_supplier_lock(supplier)
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        acquired = connection.select_value("SELECT pg_try_advisory_lock(#{NAMESPACE}, #{supplier.id.to_i})")
        return yield(false) unless acquired

        begin
          yield(true)
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{NAMESPACE}, #{supplier.id.to_i})")
        end
      end
    end
  end
end
