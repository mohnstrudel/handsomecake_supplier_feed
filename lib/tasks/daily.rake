# The daily run (Daily::Run; docs/HEROKU_DEPLOYMENT.md, step 5). Heroku
# Scheduler starts it every hour at :30, and each call does what is due and
# open of the business day's jobs: the known listings, the shop's stock and
# the daily report, each once a day from its local time; and at every call
# the listings behind the kept stock that answered "not found" some hours
# ago are read again (Stock::NotFoundCheck). By hand it does the same; no
# option forces a job (stock:check_suppliers,
# suppliers:refresh_existing, stock:reconcile and report:send do that).
#
#   bin/rails daily:run
namespace :daily do
  desc "The daily jobs (Heroku Scheduler, every hour at :30): the known listings, the shop's stock and the daily report, " \
       "each once a business day from its local time (REPORT_TIME in BUSINESS_TIME_ZONE). Writes nothing to the shop."
  task run: :environment do
    result = Daily::Run.new.call
    if result.locked
      puts "Another tick of the daily run is running: nothing was done."
      next
    end

    zone = FeedSettings.business_time_zone
    puts "Daily run of #{result.day.strftime('%d.%m.%Y')}, report at #{FeedSettings.report_time} (#{zone.tzinfo.name}):"
    Daily::Status.new(result.day).entries.each do |entry|
      line = format("  %-14s %s  %-14s %s", entry.job, entry.due_at.in_time_zone(zone).strftime("%H:%M"), entry.status.tr("_", " "), entry.detail(zone))
      puts line.rstrip
    end
    # The listings that answered "not found" (Stock::NotFoundCheck): a line
    # only where one is open or was read again in this tick.
    read = result.not_found
    puts format("  %-14s read again now: read=%d back=%d gone=%d requests=%d", "not_found", read.read, read.back, read.gone, read.requests) if read&.runs&.any?
    puts format("  %-14s broke off with an error (%s): see the log", "not_found", result.not_found_error) if result.not_found_error
    Daily::Status.new(result.day).not_found.each { |standing| puts format("  %-14s %s: %s", "not_found", standing.supplier.slug, standing.detail) }
    # A non-zero exit makes such a tick visible in `heroku logs --process-type scheduler`.
    exit 1 if result.trouble?
  end
end
