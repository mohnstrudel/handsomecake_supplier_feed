module Admin
  # The button that stops the scheduled run's writes (its drafts in the
  # stage drafts, docs/IMPORT.md, "The drafts", and the stock under
  # IMPORT_AUTOMATION_STOCK, "The stock, by itself", and the prices, "The
  # prices, by themselves"), and the one that
  # releases the stop. The
  # stop is read from the database before every product, so that it also
  # holds a run that is going; releasing it gives back what the stage allows
  # and never more: it starts no run and sets no setting. Who pressed it is
  # kept in the row, never in a log.
  class AutomationStopsController < BaseController
    def create
      stop = AutomationStop.stop!(by: current_admin.email, note: params[:note])
      EventLog.info("import.automation_stop", stop: stop.id)
      redirect_back fallback_location: admin_import_runs_path, notice: "The scheduled run writes nothing, neither a draft nor the stock or a price, until the stop is released. A write under way is finished."
    end

    def destroy
      stop = AutomationStop.active
      return redirect_back(fallback_location: admin_import_runs_path, alert: "No stop is in force.") unless stop

      stop.release!(by: current_admin.email)
      EventLog.info("import.automation_stop_released", stop: stop.id)
      redirect_back fallback_location: admin_import_runs_path,
                    notice: "The stop is released: the next scheduled run does what the stage allows (IMPORT_AUTOMATION=#{FeedSettings.import_automation_stage})."
    end
  end
end
