module Admin
  # The scheduled runs of the import (Imports::Automation::Run), as each
  # recorded itself, what stage 2 would create now (DraftCheck), and what
  # it would write of the stock now (MaintenanceCheck, #30). It changes
  # nothing: no run is started here, and the stage and the stock's switch
  # are an owner's settings (IMPORT_AUTOMATION, IMPORT_AUTOMATION_STOCK).
  # The button that stops the scheduled run's writes is
  # AutomationStopsController's.
  class ImportRunsController < BaseController
    def index
      @status = params[:status] if ImportRun::STATUSES.include?(params[:status])
      scope = ImportRun.recent
      scope = scope.where(status: @status) if @status
      @runs = paginate(scope, per_page: 40)
      @stage_two = Imports::Automation::DraftCheck.new.summary unless FeedSettings.import_automation_stage == "off"
      @stop = AutomationStop.active
      @attempts_today = ScheduledDraft.today.count
      return if FeedSettings.import_automation_stage == "off" && !FeedSettings.import_automation_stock?

      check = Imports::Automation::MaintenanceCheck.new
      @stock = check.summary
      @stock_doubts = PreparedProduct.where(id: check.in_doubt).order(:id).to_a
      @stock_today = ScheduledMaintenance.today
    end
  end
end
