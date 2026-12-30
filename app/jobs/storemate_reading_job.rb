# Reads StoreMate again on behalf of the button "Read StoreMate again" on the
# page "Purchases" (#21; docs/SHOPIFY.md, "StoreMate over its API"): what the
# Scheduler's hourly `bin/rails storemate:read` does. Never inside the
# request: an answer may take a minute. Not retried: what went wrong is kept
# as a sentence and shown on the page. Nothing schedules it.
class StoremateReadingJob < ApplicationJob
  queue_as :default

  def perform = Stock::Storemate::Reading.new.call
end
