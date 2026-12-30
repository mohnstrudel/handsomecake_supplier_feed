module Admin
  # The scheduled runs of the import (Imports::Automation::Run), as each
  # recorded itself, what stage 2 would create now (DraftCheck), what stage
  # 3 would activate now (ActivationCheck, #29), and what it would write of
  # the stock now (MaintenanceCheck, #30), which products it would set
  # to "Released in China" (PlaceCheck, #168), and what it would write of
  # the prices now (PriceCheck, #30, part 2). It changes nothing: no run is
  # started here, and the stage and the two switches are an owner's settings
  # (IMPORT_AUTOMATION, IMPORT_AUTOMATION_STOCK, IMPORT_AUTOMATION_PRICES).
  # The button that stops the scheduled run's writes is
  # AutomationStopsController's. What it wrote today is
  # Admin::AutomationNumbers', as on the dashboard.
  class ImportRunsController < BaseController
    def index
      @status = params[:status] if ImportRun::STATUSES.include?(params[:status])
      scope = ImportRun.recent
      scope = scope.where(status: @status) if @status
      @runs = paginate(scope, per_page: 40)
      @stage_two = Imports::Automation::DraftCheck.new.summary unless FeedSettings.import_automation_stage == "off"
      @stop = AutomationStop.active
      numbers = AutomationNumbers.new
      @attempts_today = numbers.drafts.used
      if FeedSettings.import_automation_creates_drafts?
        @stage_three = Imports::Automation::ActivationCheck.new.summary
        @activations_today = numbers.activations.used
        ids = @stage_three["first"] + @stage_three["due"].first(20).map(&:first)
        @activation_products = PreparedProduct.where(id: ids).includes(:sources).index_by(&:id)
      end
      return if FeedSettings.import_automation_stage == "off" && !FeedSettings.import_automation_stock?

      check = Imports::Automation::MaintenanceCheck.new
      @stock = check.summary
      @stock_doubts = PreparedProduct.where(id: check.in_doubt).order(:id).to_a
      @stock_today = numbers.stock_attempts
      @numbers = numbers
      @prices = Imports::Automation::PriceCheck.new.summary
      @price_doubts = PreparedProduct.where(id: @prices["in_doubt"]).order(:id).to_a
      @places = Imports::Automation::PlaceCheck.new.summary
      @places_given_up = PreparedProduct.where(id: @places["given_up"]).includes(:sources).order(:id).to_a
    end
  end
end
