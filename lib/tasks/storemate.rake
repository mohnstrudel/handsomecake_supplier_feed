# StoreMate over its API (#21; docs/SHOPIFY.md, "StoreMate over its API").
# Heroku Scheduler starts it every hour at :20. It asks StoreMate once and keeps
# the answer beside the uploaded exports; STOREMATE_SOURCE says which counts.
# Before that it reads the shop's numbers, by queries, and afterwards it counts
# the own units of each variant, which are only shown.
#
#   bin/rails storemate:read
namespace :storemate do
  desc "Read StoreMate's units over its API and keep them (Heroku Scheduler, every hour at :20). Needs STOREMATE_READING; moves no stock."
  task read: :environment do
    counted = Stock::Storemate::CountedReading.new.call
    result = counted.reading
    puts result.message
    if (reading = result.reading)
      puts "#{{ 'waiting' => 'The waiting reading', 'left' => 'The reading left alone' }.fetch(reading.state, 'The last good reading')}: #{reading.summary['units']} units of #{reading.purchases_count} purchases, made #{reading.generated_at.utc.iso8601}, " \
           "sales known until #{reading.sales_known_until&.utc&.iso8601 || 'not stated'}, orders StoreMate could not load: #{reading.failed_sales_count}."
    end
    puts counted.counts if counted.counts
    # A non-zero exit makes it visible in `heroku logs --process-type scheduler`.
    exit 1 if result.trouble?
  end
end
