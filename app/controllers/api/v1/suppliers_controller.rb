module Api
  module V1
    class SuppliersController < BaseController
      def index
        suppliers = Supplier.order(:name).to_a
        counts = Product.where(supplier_id: suppliers.map(&:id)).published.group(:supplier_id).count
        data = suppliers.map { |supplier| SupplierSerializer.new(supplier, product_count: counts.fetch(supplier.id, 0)).as_json }
        render json: { data: data, meta: { next_cursor: nil, has_more: false, count: data.size, order: "name asc" } }
      end
    end
  end
end
