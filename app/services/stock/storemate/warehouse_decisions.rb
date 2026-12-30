module Stock
  module Storemate
    # Which of StoreMate's warehouses count for one upload or reading: by the
    # name for an upload, all the export says, and by StoreMate's number for a
    # reading (StoremateWarehouse).
    class WarehouseDecisions
      def initialize(upload)
        @by_number = upload.api?
        @found = (@by_number ? StoremateWarehouse.by_number : StoremateWarehouse.by_name).to_h { |warehouse| [ @by_number ? warehouse.warehouse_id : warehouse.name, warehouse ] }
      end

      # true, false, or nil where nobody decided.
      def counts(number, name) = @found[@by_number ? number : name]&.counts
      # The name a warehouse had when it was decided about, or nil.
      def name(number) = @found[number]&.name
    end
  end
end
