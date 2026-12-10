module Admin
  # The scheduled runs of the import (Imports::Automation::Run), as each
  # recorded itself. It shows and changes nothing: no run is started here,
  # and the stage is the owner's setting on the app (IMPORT_AUTOMATION).
  class ImportRunsController < BaseController
    def index
      @status = params[:status] if ImportRun::STATUSES.include?(params[:status])
      scope = ImportRun.recent
      scope = scope.where(status: @status) if @status
      @runs = paginate(scope, per_page: 40)
    end
  end
end
