module Franchises
  # One creation of a franchise's entry at a time: two confirmations must
  # not each read the shop, find no entry and create one (#115). A
  # PostgreSQL session-level advisory lock, as for the supplier
  # synchronisation: it is gone by itself when the process dies.
  module Lock
    NAMESPACE = 48_218
    KEY = 1

    module_function

    # Yields true when the lock was obtained, false when another process holds it.
    def with_entries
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
