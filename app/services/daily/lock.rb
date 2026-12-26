module Daily
  # One tick of the daily run at a time: a PostgreSQL session-level advisory
  # lock, as the synchronisation, the scheduled run of the import and the
  # daily report have theirs. A tick that finds it taken does nothing.
  module Lock
    NAMESPACE = 48_216
    KEY = 1

    module_function

    # Yields true while the lock is held, false when another tick holds it.
    def with_lock(&block) = AdvisoryLock.hold(NAMESPACE, KEY, &block)
  end
end
