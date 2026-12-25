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
      def with_upload_lock(&block) = AdvisoryLock.hold(NAMESPACE, KEY, &block)
    end
  end
end
