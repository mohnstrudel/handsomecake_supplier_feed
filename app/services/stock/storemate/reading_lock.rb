module Stock
  module Storemate
    # One reading of StoreMate's API at a time. Not the lock of the uploads
    # (Lock): a reading waits for an answer, and a person's upload is not to
    # find it taken meanwhile.
    module ReadingLock
      NAMESPACE = 48_222
      KEY = 1

      module_function

      # Yields true when the lock was obtained, false while another reading runs.
      def hold(&block) = AdvisoryLock.hold(NAMESPACE, KEY, &block)
    end
  end
end
