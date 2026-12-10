require "fileutils"

module Ai
  # Turns the plan and the result of Ai::Benchmark into text for the console
  # and into files under tmp/ai_benchmark: the JSON holds everything a model
  # answered, so that the quality can be judged next to the cost.
  module BenchmarkReport
    DIRECTORY = Rails.root.join("tmp/ai_benchmark")

    module_function

    def plan_text(plan)
      totals = plan["totals"]
      lines = [
        "AI benchmark plan (an estimate: nothing was sent, nothing was written)",
        "Models: #{models_line(plan['models'])}",
        "",
        table(
          %w[Product Images Review Calls Input Output Expected Ceiling],
          plan["products"].map do |row|
            [ "#{row['product_id']} #{row['title']}", row["images"], row["images_to_review"], row["calls"], row["input_tokens"], row["output_tokens"],
              usd(row["expected_cost_usd"]), usd(row["ceiling_cost_usd"]) ]
          end
        ),
        "",
        "#{totals['products']} products, #{totals['images']} images, #{totals['calls']} model calls, about #{totals['input_tokens']} input and #{totals['output_tokens']} output tokens.",
        "Expected cost: #{usd(totals['expected_cost_usd'])}. Ceiling if every answer ran to its token limit: #{usd(totals['ceiling_cost_usd'])}.",
        "Cost cap of the run: #{plan['max_cost_usd']} USD. The daily and monthly budgets apply as well.",
        "Up to #{totals['images_to_download']} images would be fetched from the supplier's image host, at its usual request interval.",
        "",
        "Assumptions: image tokens by the provider's patch formula with the multiplier of the neighbouring model families;",
        "output tokens per call as assumed in Ai::Benchmark; one image in ten needs a closer look. The run reports the real figures."
      ]
      lines << "" << "No price is known for: #{plan['unpriced_models'].join(', ')}. These models are not called (config/ai_model_prices.yml)." if plan["unpriced_models"].any?
      lines.join("\n")
    end

    def result_text(result)
      summary = result["summary"]
      first = result["first_pass"]
      per_product = summary["cost_per_product_usd"]
      lines = [
        "AI benchmark #{result['run_key']}",
        "Models: #{models_line(result['models'])}, reasoning effort #{result['reasoning_effort']}",
        "",
        table(
          %w[Product Images Approved Review Excluded Paid Input Output Cost],
          first["products"].map do |row|
            cost = row["cost"]
            [ "#{row['product_id']} #{row['title'].to_s.truncate(44)}", row["images"], row.dig("review", "approved"), row.dig("review", "manual_review"),
              row.dig("review", "excluded"), cost["paid_calls"], cost["input_tokens"], cost["output_tokens"], row["error"] ? "failed" : usd(cost["cost_usd"]) ]
          end
        ),
        "",
        table(
          %w[Step Paid Cached Refused Input Output Reasoning Cost],
          first["by_purpose"].map do |purpose, cost|
            [ purpose, cost["paid_calls"], cost["cached_calls"], cost["refusals"], cost["input_tokens"], cost["output_tokens"], cost["reasoning_tokens"], usd(cost["cost_usd"]) ]
          end
        ),
        "",
        "Products finished: #{summary['products_finished']}, failed: #{summary['products_failed']}.",
        "Cost per product: average #{usd(per_product['average'])}, lowest #{usd(per_product['lowest'])}, highest #{usd(per_product['highest'])}.",
        "Images: #{summary['images']} (#{summary['review'].map { |status, count| "#{count} #{status}" }.join(', ')}).",
        "Total estimated cost of the run: #{usd(summary['total_cost_usd'])} of #{result['max_cost_usd']} USD allowed."
      ]
      if (second = summary["second_pass"])
        lines << "Second pass over the same products: #{second['paid_calls']} paid calls, #{second['cached_calls']} answers from the cache, " \
                 "#{second['downloads']} image downloads, #{usd(second['cost_usd'])}."
      end
      lines << "The run stopped early: #{summary['stopped']}" if summary["stopped"]
      failed = first["products"].select { |row| row["error"] }
      lines.concat([ "", "Failures:" ] + failed.map { |row| "  #{row['product_id']}: #{row['error']}" }) if failed.any?
      lines << "" << "Costs are estimates from the token counts the provider reported and the price list; the provider's invoice is what counts."
      lines.join("\n")
    end

    # Writes <run_key>.json and <run_key>.txt and returns their paths.
    def write(result, directory: DIRECTORY)
      FileUtils.mkdir_p(directory)
      base = File.join(directory, result["run_key"].gsub(/[^A-Za-z0-9._-]/, "-"))
      File.write("#{base}.json", JSON.pretty_generate(result))
      File.write("#{base}.txt", result_text(result))
      [ "#{base}.json", "#{base}.txt" ]
    end

    def models_line(models)
      models.map { |role, model| "#{role} #{model || 'none'}" }.join(", ")
    end

    def usd(amount) = amount ? "#{amount} USD" : "unknown"

    def table(header, rows)
      rows = rows.map { |row| row.map(&:to_s) }
      widths = header.each_index.map { |index| ([ header[index] ] + rows.map { |row| row[index] }).map(&:length).max }
      format_row = ->(row) { row.each_with_index.map { |cell, index| index.zero? ? cell.ljust(widths[index]) : cell.rjust(widths[index]) }.join("  ").rstrip }
      [ format_row.call(header), widths.map { |width| "-" * width }.join("  "), *rows.map(&format_row) ].join("\n")
    end
  end
end
