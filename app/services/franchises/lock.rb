module Franchises
  # One creation of a franchise's entry at a time: two confirmations must
  # not each read the shop, find no entry and create one (#115). A
  # PostgreSQL session-level advisory lock, as for the supplier
  # synchronisation: it is gone by itself when the process dies.
  #
  # A creation takes a few seconds, so a second one waits for the first
  # (two franchises confirmed one after the other are both created) and
  # gives up only after WAIT: reading the shop a second time is fine,
  # creating at the same time is not.
  module Lock
    NAMESPACE = 48_218
    KEY = 1
    WAIT = 45.seconds
    PAUSE = 0.5

    module_function

    # Yields true when the lock was obtained, false when another process
    # still held it after `wait`.
    def with_entries(wait: WAIT, pause: PAUSE, sleeper: ->(seconds) { sleep(seconds) }, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        deadline = clock.call + wait
        acquired = obtain(connection)
        until acquired || clock.call >= deadline
          sleeper.call(pause)
          acquired = obtain(connection)
        end
        return yield(false) unless acquired

        begin
          yield(true)
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{NAMESPACE}, #{KEY})")
        end
      end
    end

    def obtain(connection) = connection.select_value("SELECT pg_try_advisory_lock(#{NAMESPACE}, #{KEY})")
  end
end
