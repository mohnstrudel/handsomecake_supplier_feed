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
      def with_run_lock(&block) = AdvisoryLock.hold(NAMESPACE, KEY, &block)
    end
  end
end
