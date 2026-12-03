module Http
  # Per-host request spacing backed by PostgreSQL row locks, so the limit holds
  # across web dynos, one-off scheduler dynos and threads alike.
  #
  # Each caller reserves the next free slot for the host and sleeps until it.
  class Throttle
    def initialize(sleeper: ->(seconds) { sleep(seconds) }, clock: -> { Time.current })
      @sleeper = sleeper
      @clock = clock
    end

    def wait!(host, interval)
      interval = interval.to_f
      return 0.0 unless interval.positive?

      delay = reserve(host.to_s.downcase, interval)
      @sleeper.call(delay) if delay.positive?
      delay
    end

    private

    def reserve(host, interval)
      HttpThrottle.transaction(requires_new: true) do
        now = @clock.call
        HttpThrottle.insert_all([ { host: host, next_request_at: now, created_at: now, updated_at: now } ], unique_by: :host)
        row = HttpThrottle.lock.find_by!(host: host)
        slot = [ row.next_request_at, now ].max
        row.update_columns(next_request_at: slot + interval, updated_at: now)
        (slot - now).to_f
      end
    end
  end
end
