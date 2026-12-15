module FeedSettings
  # The values saved on the settings page (table `settings`), as
  # FeedSettings.raw reads them. No cache store: in a web request the table
  # is read once (FeedSettings::Current); everywhere else (a task, a
  # scheduled run, a job, the console) every read asks the database by the
  # unique index, so that a run sees a change at its next read.
  module Store
    module_function

    # The saved text of a key, or nil. Past Active Record's query cache,
    # which a job runs with: a value another process saved holds at the
    # next read, not at the end of the job.
    def value(key)
      overrides = Current.overrides
      return overrides[key] if overrides&.key?(key)
      return Setting.uncached { Setting.where(key: key).pick(:value) } unless Current.memo

      (Current.values ||= Setting.uncached { Setting.pluck(:key, :value).to_h })[key]
    end

    # Within the block every read takes one set, loaded once.
    def with_snapshot
      memo, values = Current.memo, Current.values
      Current.memo = true
      Current.values = nil
      yield
    ensure
      Current.memo = memo
      Current.values = values
    end

    # Within the block every read asks the table (FeedSettings::Save, which
    # reads under its lock); afterwards a request loads the table again, so
    # that what it saved is what it reads.
    def fresh
      memo = Current.memo
      Current.memo = false
      Current.values = nil
      yield
    ensure
      Current.memo = memo
      Current.values = nil
    end

    # Within the block the given keys read as if their saved value were the
    # one given (nil: as if none were saved): what a save would leave in
    # effect, read by the readers themselves, without a write.
    def as_if(values)
      previous = Current.overrides
      Current.overrides = (previous || {}).merge(values)
      yield
    ensure
      Current.overrides = previous
    end

    # The before_action of every controller: one load a request.
    def memoize! = Current.memo = true
  end
end
