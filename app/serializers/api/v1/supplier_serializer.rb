module Api
  module V1
    class SupplierSerializer
      def initialize(supplier, product_count: nil)
        @supplier = supplier
        @product_count = product_count
      end

      def as_json(*)
        checkpoint = @supplier.checkpoint
        {
          slug: @supplier.slug,
          name: @supplier.name,
          base_url: @supplier.base_url,
          active: @supplier.active,
          products_count: @product_count,
          last_successful_sync_at: @supplier.last_successful_sync_at&.utc&.iso8601,
          checkpoint: checkpoint.present? ? { completed_at: checkpoint.completed_at.utc.iso8601, newest_identity: checkpoint.data["newest_identity"] } : nil
        }
      end
    end
  end
end
