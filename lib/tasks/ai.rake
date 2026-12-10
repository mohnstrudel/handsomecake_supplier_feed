namespace :ai do
  desc "Cost proof of concept for the model work. Prints a plan; sends requests only with CONFIRM=yes. " \
       "Options: LIMIT=20 PRODUCTS=12,15 MODELS=gpt-6-luna,gpt-6.1-terra MAX_COST=5"
  task benchmark: :environment do
    limit = ENV["LIMIT"].to_s.match?(/\A\d+\z/) ? ENV["LIMIT"].to_i : 20
    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip.presence }
    products = Ai::Benchmark.products(limit: limit, ids: ids)
    abort "No published product with images was found. Synchronise the supplier first." if products.empty?

    cap = ENV["MAX_COST"].to_s.match?(/\A\d+(\.\d+)?\z/) ? BigDecimal(ENV["MAX_COST"]) : FeedSettings.ai_benchmark_max_cost_usd
    variants = ENV["MODELS"].to_s.split(",").filter_map { |model| model.strip.presence }.map { |model| Ai::Benchmark::Models.only(model) }
    variants = [ Ai::Benchmark::Models.from_settings ] if variants.empty?
    stamp = Time.current.utc.strftime("%Y%m%d-%H%M%S")
    confirmed = ENV["CONFIRM"].to_s.strip.downcase == "yes"

    problem = Images::Processor.problem
    if confirmed
      abort "OPENAI_API_KEY is not set. Nothing was sent." unless FeedSettings.ai_configured?
      abort "Images cannot be processed on this machine: #{problem}\nNothing was sent." if problem
    end

    spent = BigDecimal("0")
    variants.each_with_index do |models, index|
      run_key = variants.size > 1 ? "benchmark-#{stamp}-#{models.vision}" : "benchmark-#{stamp}"
      benchmark = Ai::Benchmark.new(products: products, run_key: run_key, max_cost: cap - spent, models: models)

      puts "" if index.positive?
      puts Ai::BenchmarkReport.plan_text(benchmark.plan)
      next unless confirmed

      puts "", "Running #{run_key} ..."
      result = benchmark.run
      spent += BigDecimal(result.dig("summary", "total_cost_usd"))
      puts "", Ai::BenchmarkReport.result_text(result)
      puts "", "Written to:", *Ai::BenchmarkReport.write(result).map { |path| "  #{path}" }
    end

    unless confirmed
      puts "", "This was the plan only. To run it, with the key in the environment:",
           "  CONFIRM=yes bin/rails ai:benchmark#{" LIMIT=#{limit}" if ENV['LIMIT']}"
      puts "Not ready to run: OPENAI_API_KEY is not set." unless FeedSettings.ai_configured?
      puts "Not ready to run: images cannot be processed on this machine: #{problem}" if problem
    end
  end

  desc "What the model calls have cost today and this month, against the budgets"
  task costs: :environment do
    summary = Ai::Budget.new.summary
    zone = FeedSettings.business_time_zone
    puts "AI cost estimate (#{zone.name}, #{Time.current.in_time_zone(zone).to_date})"
    puts "  today:      #{Ai::Cost.format(summary[:day][:spent])} of #{Ai::Cost.format(summary[:day][:limit], 2)} USD"
    puts "  this month: #{Ai::Cost.format(summary[:month][:spent])} of #{Ai::Cost.format(summary[:month][:limit], 2)} USD"

    month = AiRequest.paid.since(Time.current.in_time_zone(zone).beginning_of_month)
    rows = month.group(:purpose, :model).order(:purpose, :model).pluck(
      :purpose, :model, Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(input_tokens), 0)"), Arel.sql("COALESCE(SUM(output_tokens), 0)"), Arel.sql("COALESCE(SUM(estimated_cost), 0)")
    )
    if rows.any?
      puts "", Ai::BenchmarkReport.table(%w[Purpose Model Calls Input Output Cost], rows.map { |*cells, cost| [ *cells, "#{Ai::Cost.format(cost)} USD" ] })
    end
  end
end
