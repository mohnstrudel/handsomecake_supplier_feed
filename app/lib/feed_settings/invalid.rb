module FeedSettings
  # A saved value a later release no longer accepts: its default holds
  # (FeedSettings.raw). Said once a process and key, as `settings.invalid`
  # with the key alone: the value may be personal, and the settings page
  # and ops:check say which keys and why.
  module Invalid
    @seen = Set.new
    @lock = Mutex.new

    class << self
      def note(key)
        first = @lock.synchronize { @seen.add?(key) }
        EventLog.warn("settings.invalid", key: key) if first
      end
    end
  end
end
