module Synchronization
  # One synchronisation per supplier at a time, enforced by a PostgreSQL
  # session-level advisory lock. The lock belongs to the database session, so
  # it disappears by itself if the dyno is killed mid-run: an interrupted run
  # can never leave a supplier locked.
  module Lock
    NAMESPACE = 48_211

    module_function

    # Yields true when the lock was obtained, false when another process holds it.
    def with_supplier_lock(supplier, &block) = AdvisoryLock.hold(NAMESPACE, supplier.id, &block)
  end
end
