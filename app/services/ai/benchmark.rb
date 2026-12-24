module Ai
  # The cost proof of concept: runs the model work a product needs (content
  # review of the gallery, product analysis, franchise name, description,
  # translations) over a sample of products and reports what it cost.
  #
  #   benchmark = Ai::Benchmark.new(products: products, run_key: "benchmark-1", max_cost: BigDecimal("5"))
  #   benchmark.plan   # an estimate; sends nothing, writes nothing
  #   benchmark.run    # paid; the rake task asks for an explicit confirmation first
  #
  # A run has its own cost cap on top of the daily and monthly budgets. It
  # goes over the sample twice: the second pass must find every answer in the
  # caches, which shows that work already paid for is not paid for again.
  # Nothing is written to a shop and nothing into the supplier tables.
  class Benchmark
    PURPOSES = %w[content_review product_analysis franchise_resolution product_copy translation].freeze
    MAX_CONSECUTIVE_FAILURES = 3
    # Errors that end the run: going on could only fail again, or cost money
    # that is not there.
    FATAL = [
      BudgetExceededError, NotConfiguredError, UnknownPriceError, AuthenticationError, QuotaError,
      Http::BlockedError, Http::RobotsDisallowedError
    ].freeze

    # Assumptions of the plan, where nothing can be known before the run:
    # output tokens per call (answer plus reasoning) and how many images need
    # a closer look. The run replaces them with what the provider reports.
    ASSUMED_OUTPUT_TOKENS = { "product_analysis" => 700, "franchise_resolution" => 250, "product_copy" => 500, "translation" => 800 }.freeze
    ASSUMED_REVIEW_OUTPUT = { per_call: 300, per_image: 60 }.freeze
    ASSUMED_CLOSER_LOOKS = Rational(1, 10)

    Models = Data.define(:vision, :content, :classification, :fallback) do
      # content: the model of the descriptions and their translations, as
      # the import takes it (AI_CONTENT_MODEL, or the one chosen on the page
      # of the description prompt).
      def self.from_settings
        new(vision: FeedSettings.ai_vision_model, content: DescriptionInstruction.model_in_use,
            classification: FeedSettings.ai_classification_model, fallback: FeedSettings.ai_fallback_model)
      end

      # One model for everything, for a side-by-side comparison.
      def self.only(model) = new(vision: model, content: model, classification: model, fallback: FeedSettings.ai_fallback_model)
    end

    def self.products(limit:, ids: nil)
      scope = Product.published.not_delisted.where(id: ProductImage.select(:product_id)).includes(:supplier, :images, :variants)
      scope = scope.where(id: ids) if ids.present?
      scope.order(published_at: :desc, id: :desc).limit(limit).to_a
    end

    attr_reader :run_key

    # wording: the instructions for the description; the text in use, taken
    # once, so that both passes ask the same question.
    def initialize(products:, run_key:, max_cost:, models: Models.from_settings, known_franchises: nil, client: nil, workspaces: Images::Workspace, wording: nil)
      @products = products
      @run_key = run_key
      @max_cost = max_cost
      @models = models
      @known_franchises = known_franchises || Product.where.not(franchise: [ nil, "" ]).distinct.order(:franchise).pluck(:franchise)
      @client = client || Client.new(run_key: run_key, run_limit: max_cost)
      @workspaces = workspaces
      @wording = wording || DescriptionInstruction.wording_in_use
    end

    # --- Plan ---------------------------------------------------------------

    def plan
      rows = @products.map { |product| plan_for(product) }
      {
        "run_key" => @run_key, "models" => @models.to_h.transform_keys(&:to_s), "max_cost_usd" => Cost.format(@max_cost),
        "products" => rows,
        "totals" => {
          "products" => rows.size, "images" => rows.sum { |row| row["images"] }, "images_to_download" => rows.sum { |row| row["images_to_download"] },
          "calls" => rows.sum { |row| row["calls"] }, "input_tokens" => rows.sum { |row| row["input_tokens"] },
          "output_tokens" => rows.sum { |row| row["output_tokens"] },
          "expected_cost_usd" => sum_cost(rows, "expected_cost_usd"), "ceiling_cost_usd" => sum_cost(rows, "ceiling_cost_usd")
        },
        "unpriced_models" => [ @models.vision, @models.content, @models.classification, @models.fallback ].compact.uniq.reject { |model| PriceList.price_for(PROVIDER, model) }
      }
    end

    # --- Run ----------------------------------------------------------------

    def run
      started = Time.current
      first = pass(1)
      second = first["stopped"] ? nil : pass(2)

      {
        "run_key" => @run_key, "started_at" => started.utc.iso8601, "finished_at" => Time.current.utc.iso8601,
        "models" => @models.to_h.transform_keys(&:to_s), "reasoning_effort" => FeedSettings.ai_reasoning_effort,
        "prompt_versions" => prompt_versions, "rules_version" => ContentRules::VERSION, "max_cost_usd" => Cost.format(@max_cost),
        "first_pass" => first, "second_pass" => second, "summary" => summary(first, second)
      }
    end

    private

    # --- Plan ---------------------------------------------------------------

    def plan_for(product)
      images = product.images.to_a
      unreviewed = images.count { |image| image.sha256.nil? || !reviewed?(image.sha256) }
      requests = planned_requests(product, images.size, unreviewed)

      {
        "product_id" => product.id, "title" => product.title.to_s.truncate(60), "images" => images.size, "images_to_review" => unreviewed,
        "images_to_download" => [ unreviewed, [ images.size, Prompts::ProductAnalysis::MAX_IMAGES ].min ].max,
        "calls" => requests.size,
        "input_tokens" => requests.sum { |request, _output| Estimate.input_tokens(request) },
        "output_tokens" => requests.sum { |_request, output| output },
        "expected_cost_usd" => cost_of(requests) { |request, output| [ Estimate.input_tokens(request), output ] },
        "ceiling_cost_usd" => cost_of(requests) { |request, _output| [ Estimate.input_tokens(request), request.max_output_tokens ] }
      }
    end

    def reviewed?(sha256)
      ImageReview.by(provider: PROVIDER, model: @models.vision, prompt_version: Prompts::ContentReview::VERSION, rules_version: ContentRules::VERSION)
                 .exists?(sha256: sha256)
    end

    # [[request, assumed output tokens], ...] with stand-ins for the images:
    # the size of a contact sheet follows from the number of its tiles.
    def planned_requests(product, image_count, unreviewed)
      requests = (1..unreviewed).each_slice(Images::ContactSheet::MAX_TILES).map do |numbers|
        [ planned_review(numbers, @models.vision), ASSUMED_REVIEW_OUTPUT[:per_call] + (ASSUMED_REVIEW_OUTPUT[:per_image] * numbers.size) ]
      end
      closer_looks = (unreviewed * ASSUMED_CLOSER_LOOKS).ceil
      requests.concat(Array.new(closer_looks) { [ planned_review([ 1 ], @models.vision), ASSUMED_REVIEW_OUTPUT.values.sum ] })
      return requests if image_count.zero?

      side = Prompts::ProductAnalysis::IMAGE_SIDE
      shown = Array.new([ image_count, Prompts::ProductAnalysis::MAX_IMAGES ].min) { stand_in(side, side) }
      sample = { "heading" => "x" * 50, "paragraph" => "x" * 520, "features" => Array.new(3) { "x" * 45 } }
      facts = { "Franchise" => "x" * 20, "Characters" => "x" * 30, "Studio" => product.studio }
      facts["Material"] = material(product) if @wording.material_in_data
      facts.merge!("What the photos show" => "x" * 260, "Features" => Array.new(3) { "x" * 45 })

      requests << [ Prompts::ProductAnalysis.request(product, images: shown, model: @models.vision, description: description(product)), ASSUMED_OUTPUT_TOKENS["product_analysis"] ]
      if @known_franchises.any?
        franchise = Prompts::FranchiseResolution.request(candidate: "x" * 20, known: @known_franchises, title: product.original_title, characters: [ "x" * 30 ], model: @models.classification)
        requests << [ franchise, ASSUMED_OUTPUT_TOKENS["franchise_resolution"] ]
      end
      # A text that sends photos shows the description the photos the analysis is shown.
      copy = Prompts::ProductCopy.request(product, facts: facts, description: copy_description(product), model: @models.content, wording: @wording, photos: @wording.photos_in_data ? shown : [])
      requests << [ copy, ASSUMED_OUTPUT_TOKENS["product_copy"] ]
      requests << [ Prompts::Translation.request(sample, model: @models.content), ASSUMED_OUTPUT_TOKENS["translation"] ]
    end

    def planned_review(numbers, model)
      if numbers.size == 1
        side = Tasks::ReviewGallery::SINGLE_IMAGE_SIDE
        rendition = Images::Workspace::Rendition.new(path: File::NULL, width: side, height: side, sha256: "plan", max_side: side)
        return Prompts::ContentReview.for_image(rendition, number: numbers.first, model: model)
      end

      tile = Images::ContactSheet::TILE
      sheet = Images::ContactSheet::Sheet.new(
        path: File::NULL, width: [ numbers.size, Images::ContactSheet::COLUMNS ].min * tile,
        height: ((numbers.size + Images::ContactSheet::COLUMNS - 1) / Images::ContactSheet::COLUMNS) * tile, numbers: numbers, identity: "plan"
      )
      Prompts::ContentReview.for_sheet(sheet, model: model)
    end

    def stand_in(width, height) = ImagePart.new(identity: "plan", path: File::NULL, width: width, height: height)

    # nil when a model has no price: the plan says so instead of guessing.
    def cost_of(requests)
      total = requests.sum(BigDecimal("0")) do |pair|
        price = PriceList.price_for(PROVIDER, pair.first.model) or return nil
        input, output = yield(*pair)
        Cost.for_usage(price, Usage.from_counts(input: input, output: output))
      end
      Cost.format(total, 6)
    end

    def sum_cost(rows, key)
      return nil if rows.any? { |row| row[key].nil? }

      Cost.format(rows.sum(BigDecimal("0")) { |row| BigDecimal(row[key]) }, 6)
    end

    # --- Run ----------------------------------------------------------------

    def pass(number)
      first_id = AiRequest.maximum(:id).to_i
      failures = 0
      stopped = nil

      rows = @products.each_with_object([]) do |product, done|
        row = work_on(product)
        done << row
        failures = row["error"] ? failures + 1 : 0
        stopped = row["fatal"] || ("#{MAX_CONSECUTIVE_FAILURES} products in a row failed" if failures >= MAX_CONSECUTIVE_FAILURES)
        break done if stopped
      end

      requests = AiRequest.for_run(@run_key).where(id: (first_id + 1)..)
      rows.each { |row| row["cost"] = cost_summary(requests.where(product_id: row["product_id"])) }
      { "pass" => number, "stopped" => stopped, "products" => rows, "cost" => cost_summary(requests), "by_purpose" => PURPOSES.index_with { |purpose| cost_summary(requests.where(purpose: purpose)) } }
    end

    def work_on(product)
      row = { "product_id" => product.id, "title" => product.title, "source_url" => product.source_url, "images" => product.images.size }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      @workspaces.open(product.supplier) do |workspace|
        begin
          row.merge!(steps(product, workspace))
        ensure
          row["downloads"] = workspace.downloads.size
        end
      end
      row
    rescue *FATAL => e
      row.merge!("error" => "#{e.class.name}: #{e.message}", "fatal" => e.message)
    rescue StandardError => e
      row.merge!("error" => "#{e.class.name}: #{e.message.to_s.truncate(300)}")
    ensure
      row["duration_ms"] = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    end

    def steps(product, workspace)
      review = Tasks::ReviewGallery.new(client: @client, workspace: workspace, model: @models.vision, fallback_model: @models.fallback).call(product)
      result = { "review" => review.counts, "images_reviewed" => review.verdicts.map { |verdict| image_row(verdict) } }

      analysis = Tasks::AnalyzeProduct.new(client: @client, workspace: workspace, model: @models.vision)
                                      .call(product, verdicts: review.verdicts, description: description(product))
      return result.merge("note" => "No image passed the content review; nothing was analysed.") unless analysis
      return result.merge("analysis_refused" => analysis.refusal) if analysis.refused?

      result["analysis"] = analysis.output
      franchise = Tasks::ResolveFranchise.new(client: @client, model: @models.classification)
                                         .call(product, candidate: analysis.franchise, known: @known_franchises, characters: analysis.characters)
      result["franchise"] = { "name" => franchise.name, "source" => franchise.source.to_s, "confidence" => franchise.confidence }

      copy = Tasks::WriteCopy.new(client: @client, model: @models.content, wording: @wording, workspace: workspace)
                             .call(product, analysis: analysis.output.merge("franchise" => franchise.name || analysis.franchise), description: copy_description(product), material: material(product),
                                            verdicts: review.verdicts)
      return result.merge("copy_refused" => copy.refusal) if copy.refused?

      result["copy"] = copy.copy.merge("word_count" => copy.word_count, "within_length" => copy.within_length?)
      translation = Tasks::Translate.new(client: @client, model: @models.content).call(product, copy: copy.copy)
      result.merge("translations" => translation.translations, "translations_incomplete" => translation.incomplete, "translation_refused" => translation.refusal).compact
    end

    # The material the preparation would name (Imports::Material), for a
    # text in use that sends it; the benchmark prepares no product.
    def material(product) = Imports::Material.call(product).name

    # The lines of the supplier's description the import's analysis is given.
    def description(product) = Imports::ListingDescription.for(product).lines

    # The same lines as its description prompt is given them, a long one whole.
    def copy_description(product) = Imports::ListingDescription.for(product).long_lines

    def image_row(verdict)
      {
        "image_id" => verdict.image.id, "position" => verdict.image.position, "url" => verdict.image.original_url, "status" => verdict.status,
        "reasons" => verdict.reasons, "note" => verdict.note, "basis" => verdict.basis, "decided_by" => verdict.decided_by, "source" => verdict.source.to_s
      }
    end

    def cost_summary(requests)
      paid = requests.paid
      {
        "paid_calls" => paid.count, "cached_calls" => requests.where(status: "cached").count, "failed_calls" => requests.where(status: "failed").count,
        "refusals" => requests.where(status: "refused").count, "retries" => paid.sum(:retry_count),
        "input_tokens" => paid.sum(:input_tokens), "cached_input_tokens" => paid.sum(:cached_input_tokens),
        "cache_write_tokens" => paid.sum(:cache_write_tokens), "output_tokens" => paid.sum(:output_tokens),
        "reasoning_tokens" => paid.sum(:reasoning_tokens), "cost_usd" => Cost.format(paid.sum(:estimated_cost), 6),
        "reserved_usd" => Cost.format(paid.sum(:reserved_cost), 6), "model_seconds" => (paid.sum(:duration_ms) / 1000.0).round(1)
      }
    end

    def summary(first, second)
      finished = first["products"].reject { |row| row["error"] }
      costs = finished.map { |row| BigDecimal(row.dig("cost", "cost_usd")) }
      total = BigDecimal(first.dig("cost", "cost_usd"))
      {
        "products_finished" => finished.size, "products_failed" => first["products"].size - finished.size, "stopped" => first["stopped"] || second&.dig("stopped"),
        "total_cost_usd" => Cost.format(total + BigDecimal(second&.dig("cost", "cost_usd") || "0"), 6),
        "cost_per_product_usd" => {
          "average" => (Cost.format(costs.sum / costs.size, 6) if costs.any?), "lowest" => (Cost.format(costs.min, 6) if costs.any?),
          "highest" => (Cost.format(costs.max, 6) if costs.any?)
        },
        "images" => first["products"].sum { |row| row["images"] },
        "review" => ImageReview::STATUSES.index_with { |status| first["products"].sum { |row| row.dig("review", status).to_i } },
        "second_pass" => second && {
          "paid_calls" => second.dig("cost", "paid_calls"), "cached_calls" => second.dig("cost", "cached_calls"),
          "downloads" => second["products"].sum { |row| row["downloads"].to_i }, "cost_usd" => second.dig("cost", "cost_usd")
        }
      }
    end

    def prompt_versions
      {
        "content_review" => Prompts::ContentReview::VERSION, "product_analysis" => Prompts::ProductAnalysis::VERSION,
        "franchise_resolution" => Prompts::FranchiseResolution::VERSION, "product_copy" => @wording.version,
        "translation" => Prompts::Translation::VERSION
      }
    end
  end
end
