module Admin
  # The statue comparison of the page "Shop inventory" (owner, 2026-12-29, on
  # #165; docs/AI.md, "The statue comparison"): the page says how many
  # questions there are, what they may cost and where the run ends, and is the
  # confirmation. Its POST writes a row of model_comparison_runs and queues
  # ModelComparisonJob; the DELETE closes that row. No request asks a model.
  class InventoryModelController < BaseController
    OFF = "Model work is switched off. Switch IMPORT_AI_ENABLED on under Settings first.".freeze
    NO_KEY = "No model API key is set (OPENAI_API_KEY), so no model can be asked.".freeze
    NOTHING = "There is nothing to ask the model about.".freeze
    UNDER_WAY = "A run is under way already.".freeze
    ASKED = "Asking the model. This runs in the background and may take an hour or more. You can go on working; nothing is written to the shop.".freeze
    STOPPED = "Stopped. What was answered is kept.".freeze
    NOT_RUNNING = "No run is under way.".freeze

    def show
      @run = ModelComparisonRun.latest
      @problem = problem
      @questions = questions
      @budget = Ai::Budget.new.summary
    end

    def create
      return back(alert: problem) if problem

      size = questions&.size.to_i
      return back(alert: NOTHING) if size.zero?

      run = ModelComparisonRun.request!(by: current_admin.email, questions: size)
      return back(alert: UNDER_WAY) unless run

      ModelComparisonJob.perform_later(run.id)
      EventLog.info("statue_comparison.asked", run: run.id, admin: current_admin.id, questions: size)
      back(notice: ASKED)
    end

    def destroy
      stopped = ModelComparisonRun.find_by(state: "asking")&.stop!(by: current_admin.email)
      back(**(stopped ? { notice: STOPPED } : { alert: NOT_RUNNING }))
    end

    private

    # Why no model can be asked now, or nil.
    def problem
      return OFF unless FeedSettings.import_ai_enabled?

      NO_KEY unless FeedSettings.ai_configured?
    end

    # OlderProducts::ModelQuestions, or nil without a reading of the shop.
    def questions = (@list ||= InventoryList.new({})).reading && @list.model_questions

    def back(**flash) = redirect_to(admin_shop_inventory_path(anchor: "model"), **flash)
  end
end
