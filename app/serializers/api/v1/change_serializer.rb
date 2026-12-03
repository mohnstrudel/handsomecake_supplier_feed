module Api
  module V1
    class ChangeSerializer
      def initialize(change)
        @change = change
      end

      def as_json(*)
        {
          id: @change.id,
          product_id: @change.product_id,
          change_type: @change.change_type,
          field: @change.field_name,
          previous_value: @change.previous_value,
          new_value: @change.new_value,
          detected_at: @change.detected_at.utc.iso8601,
          sync_run_id: @change.sync_run_id
        }
      end
    end
  end
end
