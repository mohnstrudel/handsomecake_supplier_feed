module Api
  module V1
    class SyncRunsController < BaseController
      def index
        page = CursorPaginator.new(scope.includes(:supplier), order_column: "started_at", limit: page_limit, cursor: params[:cursor]).page
        render_page(page, page.records.map { |run| SyncRunSerializer.new(run).as_json }, order: "started_at desc, id desc")
      end

      def latest
        run = scope.includes(:supplier).where.not(status: "skipped").recent.first or raise ActiveRecord::RecordNotFound
        render json: { data: SyncRunSerializer.new(run).as_json }
      end

      private

      def scope
        runs = SyncRun.all
        if (supplier = supplier_param)
          runs = runs.where(supplier: supplier)
        end
        if (statuses = list_param(:status, SyncRun::STATUSES))
          runs = runs.where(status: statuses)
        end
        runs
      end
    end
  end
end
