module Admin
  class SyncRunsController < BaseController
    def index
      scope = SyncRun.includes(:supplier).recent
      scope = scope.where(status: params[:status]) if SyncRun::STATUSES.include?(params[:status])
      scope = scope.joins(:supplier).where(suppliers: { slug: text_param(:supplier) }) if text_param(:supplier)
      @runs = paginate(scope, per_page: 40)
      @suppliers = Supplier.order(:name)
      @catalogue_walks = Admin::CatalogueWalks.new(@suppliers.select(&:active)).rows
    end

    def show
      @run = SyncRun.includes(:supplier).find(params[:id])
      @changes = @run.product_changes.includes(:product).order(detected_at: :desc, id: :desc).limit(200)
    end

    # Starts a synchronisation in the background of this web process. Scheduled
    # runs use the rake task; both paths share the per-supplier lock.
    def create
      supplier = Supplier.active.find_by!(slug: params[:supplier])
      mode = %w[incremental refresh retry].include?(params[:mode]) ? params[:mode] : "incremental"
      SupplierSyncJob.perform_later(supplier.id, mode: mode)
      redirect_to admin_sync_runs_path, notice: "#{mode.capitalize} synchronisation of #{supplier.name} started. Reload to follow its progress."
    end
  end
end
