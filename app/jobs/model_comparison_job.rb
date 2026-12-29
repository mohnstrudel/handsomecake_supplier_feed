# Asks a model about the products that need clarification and the listings
# beside them, on behalf of the confirmed button of the page "Shop inventory"
# (owner, 2026-12-29, on #165; docs/AI.md, "The statue comparison"). A person
# starts each run; nothing schedules it.
#
# It works in slices like ShopPicturesJob: a slice belongs to one number
# (ModelComparisonRun#claim!), holds a lock while it works, and queues the
# next number for RESUME_AFTER before it does, so that a run goes on after a
# restart. Each slice works out anew what is left to ask
# (OlderProducts::ModelQuestions): an answered question is not among it.
#
# A run ends, with what was answered kept, when a person stops it, the
# ceiling of all runs or a budget is reached, model work is switched off, a picture
# server refuses, the model's API refuses the key, the credit or the model,
# or one of them does not answer FAILED_IN_A_ROW products in a row, however
# many slices these take (ModelComparisonRun#in_a_row). A picture server that
# sends web pages in place of pictures is such a one as well. A product that
# cannot be asked about, since the API does not take its question or a picture
# of it is none, is noted (ModelComparisonRun#failures), and the run goes on:
# that is no sign of a service that is down. Products that got no
# answer before are asked about after all others.
#
# It writes model_comparisons and its own run, what a paid call records
# (ai_requests, ai_results, image_reviews), the pictures that review did not
# approve (held_back_pictures), and a refusal of the supplier's
# picture server as the synchronisation records one. Nothing else: no class, no
# word of a person, no stock.
class ModelComparisonJob < ApplicationJob
  # One slice at a time, in whatever process.
  module Lock
    NAMESPACE = 48_221
    def self.hold(&block) = AdvisoryLock.hold(NAMESPACE, 1, &block)
  end

  SLICE = 3.minutes
  RESUME_AFTER = SLICE + 2.minutes
  LOOK_AGAIN = 1.minute
  PRIORITY = 50
  FAILED_IN_A_ROW = OlderProducts::AskModel::PAGES_IN_A_ROW

  KEPT = "What was answered is kept, and the next run goes on from there.".freeze
  OFF = "Model work is switched off (IMPORT_AI_ENABLED), so nothing was asked any more. #{KEPT}".freeze
  NO_KEY = "No model API key is set (OPENAI_API_KEY), so nothing was asked. #{KEPT}".freeze
  NO_SUPPLIER = "There is no supplier whose catalogue could be compared.".freeze
  CEILING = "The USD #{ModelComparisonRun::CEILING.to_i} for all runs together are used up. What was answered is kept.".freeze
  BUDGETS = { daily: "The day's budget for model work is used up (AI_DAILY_BUDGET_USD). #{KEPT}", monthly: "The month's budget for model work is used up (AI_MONTHLY_BUDGET_USD). #{KEPT}" }.freeze
  HELD_BACK = "The supplier refused a request, so none of its pictures is asked for until a synchronisation has gone through. #{KEPT}".freeze
  REFUSED = "A picture server refused a request (%s), so the run stopped. #{KEPT} Wait a day before you start it again.".freeze
  UNANSWERED = "#{FAILED_IN_A_ROW} products in a row could not be asked about, since a picture server or the model's API did not answer. #{KEPT} Try again later.".freeze
  PAGES = "A picture server sent web pages in place of pictures for #{FAILED_IN_A_ROW} products in a row. #{KEPT} Try again later.".freeze
  PROVIDER = "The model's API refused the requests (%s). Whoever runs the application has to look at it. #{KEPT}".freeze
  NO_LIBRARY = "The app cannot open pictures (%s), so nothing was asked.".freeze
  BROKE = "The run broke off with an error of the application. #{KEPT}".freeze

  queue_as :default
  queue_with_priority PRIORITY

  def perform(run_id, slice = 0)
    run = ModelComparisonRun.find_by(id: run_id)
    return unless run&.turn?(slice)

    ended = Lock.hold do |held|
      next :locked unless held

      take_up(run, slice) && work(run)
    end
    # Queued once the lock is free, or the next slice would find it taken.
    case ended
    when :locked then again(run, slice, wait: LOOK_AGAIN)
    when :goes_on then again(run, slice + 1)
    end
  end

  private

  def again(run, slice, wait: nil)
    self.class.set(**{ wait: wait }.compact).perform_later(run.id, slice)
    nil
  end

  # The turn and the slice that goes on if this one is cut off, both or neither.
  def take_up(run, slice)
    run.class.transaction { run.claim!(slice) && (again(run, slice + 1, wait: RESUME_AFTER) || true) }
  end

  # :goes_on where another slice is needed, or nil.
  def work(run)
    ends = Time.current + SLICE
    return stop(run, OFF) unless FeedSettings.import_ai_enabled?
    return stop(run, NO_KEY) unless FeedSettings.ai_configured?
    return stop(run, CEILING) if ModelComparisonRun.used_up?
    problem = Images::Processor.problem and return stop(run, format(NO_LIBRARY, problem))

    supplier, products = left(run)
    return stop(run, NO_SUPPLIER) unless supplier
    return stop(run, HELD_BACK) if Synchronization::CardPictures.refused_until(supplier) || Shopify::ListingReading.held_back(supplier)

    ask(run, supplier, products, ends)
  rescue StandardError => e
    stop(run, BROKE, error: e)
    raise
  end

  # The supplier, and the products there is a question about that this run is not
  # done with, those that got no answer before last. The comparison itself is let go of.
  def left(run)
    list = Admin::InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB)
    done, failed = run.done_with, ModelComparisonRun.failed
    [ list.comparison.catalogue.supplier, list.model_questions.products.reject { |product| done.include?(product.id) }.partition { |product| failed.exclude?(product.id) }.flatten ]
  end

  def ask(run, supplier, products, ends)
    started = Time.current
    asker = OlderProducts::AskModel.new(run, supplier)
    once_more = false
    products.each do |product|
      return :goes_on if Time.current >= ends
      return unless run.take!(product.id)

      why = no_answer(asker, product)
      why ? run.failed!(product.id, why) : run.answered!(product.id)
      once_more ||= why == "no_answer"
      next run.met!(ModelComparisonRun::SILENT) unless why == "no_answer"
      return stop(run, UNANSWERED) if run.missed!(ModelComparisonRun::SILENT) >= FAILED_IN_A_ROW
    end
    once_more ? :goes_on : finish(run)
  rescue OlderProducts::AskModel::Closed
    nil
  rescue OlderProducts::AskModel::PagesOnly => e
    stop(run, PAGES, error: e)
  rescue OlderProducts::AskModel::SwitchedOff
    stop(run, OFF)
  rescue Ai::BudgetExceededError => e
    stop(run, e.limit == :run ? CEILING : BUDGETS.fetch(e.limit))
  rescue Ai::AuthenticationError, Ai::QuotaError, Ai::UnknownPriceError, Ai::NotConfiguredError => e
    stop(run, format(PROVIDER, e.class.name.demodulize), error: e)
  rescue Ai::ProviderError => e
    # Only what says that the API has no such model gets here (#no_answer).
    stop(run, format(PROVIDER, "HTTP #{e.status}"), error: e)
  rescue *Images::SmallFile::REFUSALS => e
    # The shop's picture server says nothing about the supplier.
    Synchronization::CardPictures.refused!(supplier, e, started: started, requests: 1) unless Images::SmallFile.at_the_shop?(e.url)
    stop(run, format(REFUSED, e.status ? "HTTP #{e.status}" : e.class.name.demodulize), error: e)
  end

  # Asks about the product: nil, or why there is no answer (ModelComparisonRun::FAILURES).
  def no_answer(asker, product)
    "picture" unless asker.about(product)
  rescue Ai::AuthenticationError, Ai::QuotaError
    raise
  rescue OlderProducts::AskModel::Unanswered
    "no_answer"
  rescue Images::Error
    "picture"
  rescue Ai::ProviderError => e
    raise if e.status == 404

    e.retryable? ? "no_answer" : "question"
  end

  def finish(run)
    run.complete!
    EventLog.info("statue_comparison.complete", run: run.id, slices: run.slices, answers: run.model_comparisons.count, without: run.failures.size, spent: ModelComparisonRun.spent.to_s("F"))
    nil
  end

  def stop(run, why, error: nil)
    run.end!(why, error: error)
    EventLog.warn("statue_comparison.ended", run: run.id, error: error&.class&.name, answers: run.model_comparisons.count, without: run.failures.size, spent: ModelComparisonRun.spent.to_s("F"))
    nil
  end
end
