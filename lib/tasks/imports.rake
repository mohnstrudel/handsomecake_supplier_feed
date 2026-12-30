namespace :imports do
  desc "Prepare supplier products for the shop (no shop is written to). Options: LIMIT=20 PRODUCTS=12,15. " \
       "A model is asked only with IMPORT_AI_ENABLED=true and a key."
  task prepare: :environment do
    limit = ENV["LIMIT"].to_s.match?(/\A\d+\z/) ? ENV["LIMIT"].to_i : 20
    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    products = Imports::Runner.products(limit: limit, ids: ids)
    abort "No extracted product was found. Synchronise the supplier first." if products.empty?

    stamp = Time.current.utc.strftime("%Y%m%d-%H%M%S")
    result = Imports::Runner.new(products: products, run_key: "prepare-#{stamp}").call

    rows = result.rows.map do |row|
      prepared = row.prepared
      # A step that only waits for another step says nothing new.
      open = prepared ? prepared.steps.select { |step| step.failed? || (step.blocked? && !step.blocked_reason.to_s.start_with?("waiting_for_")) } : []
      waiting = open.map { |step| "#{step.name}: #{step.blocked_reason || step.error&.dig('class')}" }
      [
        row.product.id, row.error ? "error" : (row.locked ? "locked" : prepared.state), row.ran.size,
        (prepared&.title || row.product.title).to_s.truncate(60),
        (row.error || [ *waiting, *prepared.exclusion_reasons.map { |reason| reason["code"] }, *prepared.review_reasons.map { |reason| reason["code"] } ].uniq.join(", ")).to_s.truncate(90)
      ]
    end
    puts Ai::BenchmarkReport.table([ "Product", "State", "Steps run", "Title", "Open points" ], rows)

    puts "", "States: #{result.rows.filter_map { |row| row.prepared&.state }.tally.sort.map { |state, count| "#{count} #{state}" }.join(', ')}."
    puts "Stopped: #{result.stopped}" if result.stopped
    case result.ai_stop
    when "ai_disabled" then puts "No model was asked: IMPORT_AI_ENABLED is not set. Steps that need one are waiting."
    when "ai_not_configured" then puts "No model was asked: OPENAI_API_KEY is not set. Steps that need one are waiting."
    when nil then nil
    else puts "Model work stopped during the run: #{result.ai_stop}. The remaining steps are waiting."
    end
  end

  desc "The scheduled run (Heroku Scheduler, every hour). IMPORT_AUTOMATION says what it does: off by default; " \
       "dry_run prepares what is new or due again and reads what a push would do, and writes nothing to the shop; " \
       "drafts does the same and then creates the new products nothing stands in the way of as drafts in the shop IMPORT_AUTOMATION_SHOP names, " \
       "at most IMPORT_AUTOMATION_DRAFTS_PER_RUN a run and IMPORT_AUTOMATION_DRAFTS_PER_DAY a day."
  task automate: :environment do
    trigger = ENV["DYNO"].to_s.start_with?("scheduler") ? "scheduler" : "cli"
    result = Imports::Automation::Run.new(trigger: trigger).call
    run = result.run
    if run.nil?
      stages = FeedSettings::IMPORT_AUTOMATION_STAGES.join(", ")
      puts(result.unknown ? "IMPORT_AUTOMATION=#{result.unknown} is not a stage of this version (#{stages}): it counts as off. Nothing was done." : "IMPORT_AUTOMATION is off: nothing was done.")
      next
    end

    numbers = ->(*names) { names.map { |name| run.number(name) } }
    puts format("Run %d (%s, %s): %s after %.1f s.", run.id, run.stage, run.trigger, run.status.tr("_", " "), run.duration.to_f)
    unless run.skipped?
      puts format("Prepared: new listings %d (%d wait), taken up again %d (%d wait), left to a person %d, failed %d; steps run %d.",
                  *numbers.call(:listings_new, :listings_waiting, :products_again, :products_waiting, :products_left, :products_failed, :steps_run))
      puts "Model: #{run.number(:ai_requests)} calls, #{Ai::Cost.format(run.ai_cost_usd)} USD."
      puts format("Dry runs: would create %d, would complete %d, blocked %d, nothing to send %d; left to a person %d, waiting %d.",
                  *numbers.call(:dry_runs_create, :dry_runs_complete, :dry_runs_blocked, :dry_runs_nothing, :dry_runs_left, :dry_runs_waiting))
      if run.creates_drafts?
        puts format("Drafts: created %d, incomplete %d, failed %d, blocked %d; left to a person %d, waiting %d.",
                    *numbers.call(:drafts_created, :drafts_incomplete, :drafts_failed, :drafts_blocked, :drafts_left, :drafts_waiting))
        puts "The writes ended: #{Imports::Automation::WRITE_STOPS.fetch(run.write_stop, run.write_stop)} (#{run.write_stop})." if run.write_stop
      end
      if run.keeps_stock
        puts format("Stock: written %d, incomplete %d, failed %d, blocked %d; nothing to send %d, left %d, waiting %d.",
                    *numbers.call(:stock_written, :stock_incomplete, :stock_failed, :stock_blocked, :stock_nothing, :stock_left, :stock_waiting))
        puts format("Released in China: set %d, failed %d, waiting %d; warehouse locations read %d.", *numbers.call(:places_written, :places_failed, :places_waiting, :places_read))
        puts "The stock writes ended: #{Imports::Automation::STOCK_STOPS.fetch(run.stock_stop, run.stock_stop)} (#{run.stock_stop})." if run.stock_stop
      end
      if run.keeps_prices
        puts format("Prices: written %d, incomplete %d, failed %d, blocked %d; nothing to send %d, left %d, waiting %d.",
                    *numbers.call(:prices_written, :prices_incomplete, :prices_failed, :prices_blocked, :prices_nothing, :prices_left, :prices_waiting))
        puts "The price writes ended: #{Imports::Automation::PRICE_STOPS.fetch(run.price_stop, run.price_stop)} (#{run.price_stop})." if run.price_stop
      end
      if run.activates?
        puts format("Activations: done %d, incomplete %d, failed %d, blocked %d; nothing to send %d, left %d, waiting %d.",
                    *numbers.call(:activations_done, :activations_incomplete, :activations_failed, :activations_blocked, :activations_nothing, :activations_left,
                                  :activations_waiting))
        puts "The activations ended: #{Imports::Automation::ACTIVATE_STOPS.fetch(run.activate_stop, run.activate_stop)} (#{run.activate_stop})." if run.activate_stop
      end
    end
    run.notes.each { |note| puts "  - #{note['detail']}" }
    # A non-zero exit makes such a run visible in `heroku logs --process-type scheduler`.
    exit 1 if run.failed? || run.blocked?
  end

  desc "Make the visual fingerprints of approved photos of products in the shop that were reviewed before fingerprints existed. " \
       "Options: LIMIT=100 (at most 500) AFTER=<prepared image ID>. Fetches files from the image host; asks no model."
  task fingerprints: :environment do
    number = ->(name) { ENV[name].to_s.match?(/\A\d+\z/) ? ENV[name].to_i : nil }
    result = Imports::Fingerprints.new(limit: number.call("LIMIT") || Imports::Fingerprints::DEFAULT_LIMIT, after: number.call("AFTER")).call
    counts = result.counts

    puts format("Made from the fetched file: %d. Taken from a row with the same file: %d.", counts["made"], counts["copied"])
    puts format("Left without one: gone at the supplier %d, changed since the review %d, unreadable %d, download failed %d.",
                counts["gone"], counts["changed"], counts["unreadable"], counts["failed"])
    puts(result.last_id ? "Last prepared image: #{result.last_id}. Go on with AFTER=#{result.last_id}." : "No photo was dealt with.")
    puts "Photos after it that still have no fingerprint: #{result.left}."
    if result.refused
      # AGENTS.md, rule 7: a refusal ends the task and is not tried again by itself.
      warn "The image host refused access: #{result.refused}. The task ended there."
      exit 1
    end
  end

  desc "Once after the deploy of #71: lapse the open successor proposals that no longer stand (a listing paused, excluded or gone before). " \
       "Reads and writes import tables only; a repeat changes nothing."
  task lapse_proposals: :environment do
    result = Imports::Successors::Lapse.sweep(by: Imports::Successors::AUTOMATIC)

    result.lapsed.each do |row|
      puts "Lapsed: proposal #{row.id} (prepared product #{row.prepared_product_id}, new listing's prepared product #{row.successor_id}): " \
           "#{row.lapse_reason}, #{Imports::Successors.lapsed_text(row.lapse_reason)}."
    end
    puts "Lapsed: #{result.lapsed.size}. Still open: #{result.standing}. Left because a product is being worked on: #{result.busy}."
    puts "Run it again later for those." if result.busy.positive?
  end

  desc "How many listings that wait for a person because of their variants have lines in the supplier's description the variant question carries (#96), " \
       "how many have an option of versions that holds nothing (#101), and how many are read once more by code (#116). " \
       "PRODUCT=<supplier product ID> prints those lines for one listing. Reads the database only: asks no model, writes nothing."
  task variant_evidence: :environment do
    if ENV["PRODUCT"].present?
      product = Product.find_by(id: ENV["PRODUCT"].to_s[/\A\d+\z/]) or abort "No supplier product #{ENV['PRODUCT'].to_s.truncate(20)}."
      lines = Imports::VariantEvidence.lines(product)
      puts(lines.any? ? lines.each_with_index.map { |line, index| "Line #{index + 1}: #{line}" } : "The description leaves no line after the cut.")
      next
    end

    counts = Imports::VariantEvidence.new.counts
    puts "Listings not in the shop that wait for a person because of their variants: #{counts.waiting}."
    puts "  with a line of the description after the cut: #{counts.with_lines}"
    puts "  with a line that names one of their option values: #{counts.naming}"
    puts "  with an option of two or three versions that holds nothing (asked again once by #101): #{counts.pending}"
    puts "  with two options that are put together into editions such as \"Regular A\" (read once more by code, #116): #{counts.pairs}"
    puts "  with every variant's edition set by a person (read once more by code, #116): #{counts.set}"
    puts "Listings not in the shop, waiting or not, whose two options would be put together but for editions their variants hold from an earlier run " \
         "(they stay; a person sets other ones in the variants' table): #{counts.held}."
  end

  desc "How many listings wait for a person because of a concern of the product analysis, and how many of those asked again by version 3 lost theirs (#98). " \
       "LIST=yes prints the concerns before and after, and what the model said of the versions. Reads the database only: asks no model, writes nothing."
  task concerns: :environment do
    evidence = Imports::ConcernEvidence.new
    counts = evidence.counts
    puts "Listings not in the shop that wait for a person because of a concern of the analysis: #{counts.waiting}."
    puts "  with no other open reason: #{counts.alone}"
    version = Ai::Prompts::ProductAnalysis::VERSION
    puts "Listings version #{Imports::ConcernEvidence::EARLIER} of the question named a concern of: #{counts.earlier}."
    puts "  answered by version #{version}, without a concern: #{counts.lost}"
    puts "  answered by version #{version}, with a concern: #{counts.kept}"
    puts "  not answered by version #{version} yet (to be asked, waiting, failed or refused): #{counts.unanswered}"
    puts "  not asked again by itself (in the shop, excluded, held, accepted, or nothing left to ask about): #{counts.left}"
    next unless ENV["LIST"] == "yes"

    evidence.comparisons.each do |row|
      puts "", "Supplier product #{row.product.id}: #{row.product.title.to_s.truncate(80)}"
      row.before.each { |concern| puts "  before:   #{concern}" }
      row.after.each { |concern| puts "  now:      #{concern}" }
      puts "  now:      no concern" if row.lost?
      puts "  versions: #{row.versions_seen}" if row.versions_seen.present?
    end
  end

  desc "How many prepared products have a variant with a lettered edition (A, Regular A), and for how many the supplier's words, the photos or a person say what every letter " \
       "stands for, and how many questions a model is asked because of it (#117). Reads the database only: asks no model, writes nothing."
  task version_lines: :environment do
    counts = Imports::VersionLineEvidence.new.counts
    puts "Prepared products with a lettered variant: #{counts.lettered} (in the shop: #{counts.in_shop})."
    puts "  a line for every letter: #{counts.explained} (in the shop: #{counts.in_shop_explained})"
    puts "  a letter without a line: #{counts.lettered - counts.explained} (in the shop: #{counts.in_shop - counts.in_shop_explained})"
    puts "  the photos to be asked what the letters stand for, one question to a model each: #{counts.ask} (only products the shop does not have)"
    puts "    of them ready now: #{counts.ask_ready}; with a description that is translated once more where the photos give lines: #{counts.ask_translate}"
    puts "  a line to translate with the description, one question to a model each: #{counts.translate} (only products the shop does not have)"
  end

  desc "Where the prepared products stand"
  task status: :environment do
    puts "Prepared products: #{PreparedProduct.prepared_for_shop.count}"
    PreparedProduct.prepared_for_shop.group(:state).order(:state).count.each { |state, count| puts "  #{state.ljust(10)} #{count}" }

    stock_only = PreparedProduct.where(hold: "stock_only").count
    puts "Beside them, taken in for their stock alone: #{stock_only}" if stock_only.positive?

    waiting = ImportStep.where(status: "blocked").where.not("blocked_reason LIKE 'waiting_for_%'").group(:name, :blocked_reason).order(:name).count
    puts "", "Steps that wait:" if waiting.any?
    waiting.each { |(name, reason), count| puts "  #{name.ljust(14)} #{reason.to_s.ljust(22)} #{count}" }

    failed = ImportStep.where(status: "failed").group(:name).order(:name).count
    puts "", "Steps that failed:" if failed.any?
    failed.each { |name, count| puts "  #{name.ljust(14)} #{count}" }

    reasons = PreparedProduct.where(state: "review").pluck(:review_reasons).flatten.map { |reason| reason["code"] }.tally.sort_by { |code, count| [ -count, code ] }
    puts "", "Why products need a person:" if reasons.any?
    reasons.each { |code, count| puts "  #{code.ljust(28)} #{count}" }
  end
end

namespace :pricing do
  desc "Read the ECB's reference rate and store it"
  task rates: :environment do
    rate = Pricing::ExchangeRates.refresh!
    puts "1 EUR = #{rate.rate.to_s('F')} USD (ECB reference rate of #{rate.rate_date.iso8601})"
  end

  desc "Show the price calculation for a full price in USD: USD=609 [RATE=1.0865]"
  task quote: :environment do
    abort "Give the supplier's full price: USD=609" unless ENV["USD"].to_s.match?(/\A\d+(\.\d{1,2})?\z/)

    full_price = BigDecimal(ENV["USD"])
    if ENV["RATE"].to_s.match?(/\A\d+(\.\d+)?\z/)
      rate = BigDecimal(ENV["RATE"])
      origin = "given"
    else
      stored = Pricing::ExchangeRates.current or abort "No recent ECB rate is stored. Run bin/rails pricing:rates, or give RATE=1.0865."
      rate = stored.rate
      origin = "ECB, #{stored.rate_date.iso8601}"
    end

    quote = Pricing::Calculator.call(full_price_usd: full_price, usd_per_eur: rate, surcharge_eur: 0)
    puts "Full price at the supplier: #{full_price.to_s('F')} USD"
    puts "Rate: 1 EUR = #{rate.to_s('F')} USD (#{origin})"
    case quote.status
    when :below_minimum then puts "Below #{Pricing::Rules::MINIMUM_USD} USD: not imported."
    when :manual_price then puts "From #{Pricing::Rules::MANUAL_FROM_USD} USD on a person sets the price. Purchase price: #{quote.purchase_price_eur.to_s('F')} EUR."
    else
      puts "Purchase price: #{quote.purchase_price_eur.to_s('F')} EUR (including #{Pricing::Rules::GOODS_FLAT_EUR} EUR flat)"
      puts "Shipping: #{quote.shipping_cost_eur.to_i} EUR"
      puts "Gross price before rounding: #{quote.gross_price_eur.to_s('F')} EUR"
      puts "Cost per item: #{quote.cost_per_item_eur.to_s('F')} EUR"
      if quote.rounded_up
        prices = Pricing::Rules::SURCHARGES.map { |surcharge| Pricing::Calculator.call(full_price_usd: full_price, usd_per_eur: rate, surcharge_eur: surcharge).price_eur.to_i }
        puts "Price: #{prices.join(', ')} EUR, depending on the variant's surcharge (#{Pricing::Rules::SURCHARGES.join(', ')})"
      else
        puts "Price: #{quote.price_eur.to_i} EUR (exactly a multiple of ten, no surcharge)"
      end
    end
  end
end
