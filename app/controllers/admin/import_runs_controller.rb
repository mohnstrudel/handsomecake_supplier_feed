module Admin
  # The scheduled runs of the import (Imports::Automation::Run), as each
  # recorded itself, and what stage 2 would create now (DraftCheck). It
  # changes nothing: no run is started here, and the stage is the owner's
  # setting on the app (IMPORT_AUTOMATION). The button that stops the drafts
  # is AutomationStopsController's.
  class ImportRunsController < BaseController
    def index
      @status = params[:status] if ImportRun::STATUSES.include?(params[:status])
      scope = ImportRun.recent
      scope = scope.where(status: @status) if @status
      @runs = paginate(scope, per_page: 40)
      @stage_two = Imports::Automation::DraftCheck.new.summary unless FeedSettings.import_automation_stage == "off"
      @stop = AutomationStop.active
      @attempts_today = ScheduledDraft.today.count
    end
  end
end
