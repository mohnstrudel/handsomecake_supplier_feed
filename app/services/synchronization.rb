# Supplier-independent synchronisation: catalog scanning, product persistence,
# change detection, checkpoints and locking. Talks to suppliers only through
# Suppliers::BaseAdapter.
module Synchronization
  class Error < StandardError; end
  # The catalog scan could not be completed; the checkpoint must not advance.
  class IncompleteScanError < Error; end
  class IdentityConflictError < Error; end
end
