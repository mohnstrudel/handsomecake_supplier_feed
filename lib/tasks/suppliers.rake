# Synchronisation entry points. All of them are safe to run from Heroku
# Scheduler: state lives in PostgreSQL, runs are locked per supplier and
# time-boxed (SYNC_MAX_RUNTIME_SECONDS).
#
#   bin/rails suppliers:sync                   # incremental sync of every active supplier
#   bin/rails "suppliers:sync[fnc]"            # one supplier
#   bin/rails "suppliers:initial_sync[fnc]" PAGES=3
#   bin/rails "suppliers:initial_sync[fnc]" UNTIL=21500
#   bin/rails suppliers:refresh_existing       # re-check a batch of known products
#   bin/rails suppliers:retry_failed           # retry failed extractions
#   bin/rails "suppliers:import[https://...]"  # one product by URL
#   bin/rails suppliers:picture_dates          # the date of the first picture, from the stored addresses: no request
#   bin/rails "suppliers:catalogue[fnc]"       # where the walk of the whole catalogue stands: no request
#   bin/rails "suppliers:catalogue[fnc]" START=yes BY=<who>    # opens a walk; the hourly suppliers:sync reads it on
#   bin/rails "suppliers:catalogue[fnc]" STOP=yes BY=<who>     # ends it
#   bin/rails "suppliers:catalogue[fnc]" RESUME=yes BY=<who>   # lets a blocked walk go on
#     on Heroku the two words go into one -e: heroku run -e 'START=yes;BY=<who>' -- bin/rails "suppliers:catalogue[fnc]"
#   bin/rails suppliers:status
namespace :suppliers do
  def sync_suppliers(slug)
    scope = Supplier.active.order(:id)
    scope = scope.where(slug: slug) if slug.present?
    suppliers = scope.to_a
    abort "No active supplier#{" with slug #{slug.inspect}" if slug.present?} found. Run bin/rails db:seed first." if suppliers.empty?
    suppliers
  end

  def sync_options
    {
      pages: ENV["PAGES"].presence&.to_i,
      until: ENV["UNTIL"].presence,
      max_pages: ENV["MAX_PAGES"].presence&.to_i,
      detail_limit: ENV["DETAIL_LIMIT"].presence&.to_i,
      max_runtime: ENV["MAX_RUNTIME"].presence&.to_i,
      force: ENV["FORCE"].present? ? true : nil
    }.compact
  end

  # walk: after the supplier's own run, an open walk of its catalogue is read
  # on by one slice (Synchronization::CatalogueWalk). Only suppliers:sync
  # says so: the walk has no entry and no schedule of its own. After it come
  # the listings a person asked for on "Take in for the stock"
  # (Synchronization::StockListings), and last a portion of the pictures the
  # catalogue's cards show (Synchronization::CardPictures), under the same
  # condition.
  def run_sync(slug, mode, walk: false)
    trigger = ENV["DYNO"].to_s.start_with?("scheduler") ? "scheduler" : "cli"
    walks = []
    runs = sync_suppliers(slug).map do |supplier|
      run = Synchronization::Runner.new(supplier, mode: mode, trigger: trigger, options: sync_options).call
      puts format(
        "%-10s %-11s %-11s pages=%d discovered=%d created=%d updated=%d unchanged=%d failed=%d deferred=%d requests=%d %.1fs",
        supplier.slug, run.mode, run.status, run.pages_scanned, run.products_discovered, run.products_created,
        run.products_updated, run.products_unchanged, run.products_failed, run.products_deferred, run.requests_count,
        run.duration_ms.to_i / 1000.0
      )
      run.error_summary.first(5).each { |error| puts "  ! [#{error['scope']}] #{error['message']}" }
      if walk
        walks << (slice = walk_on(supplier, run))
        read_for_stock(supplier, run, slice)
        read_pictures(supplier, run, slice)
      end
      run
    end
    # A non-zero exit makes failed scheduler runs visible in `heroku logs --process-type scheduler`.
    exit 1 if runs.any? { |run| %w[failed blocked].include?(run.status) } || walks.compact.any? { |slice| slice.walk.blocked? }
  end

  # What goes wrong with the walk is the walk's: the supplier's run, and the
  # entry's exit status for it, stay what they were.
  def walk_on(supplier, run)
    slice = Synchronization::CatalogueWalk.after_sync(supplier, run)
    return nil if slice.nil?

    walk = slice.walk
    puts format(
      "%-10s catalogue   %-11s slice=%s pages=%d cards=%d read=%d seen=%d%s",
      supplier.slug, walk.status, slice.outcome, slice.pages, slice.cards, walk.pages_read, walk.cards_seen,
      walk.stated_total ? " of=#{walk.stated_total}" : ""
    )
    puts "  ! #{slice.error}: bin/rails \"suppliers:catalogue[#{supplier.slug}]\" says where the walk stands" if slice.error
    slice
  rescue StandardError => e
    EventLog.error("walk.crashed", supplier: supplier.slug, error: e.class.name, backtrace: e.backtrace&.first(5))
    puts format("%-10s catalogue   ! %s: the walk was not read on", supplier.slug, e.class.name)
    nil
  end

  # A portion of the listings behind the shop's older products. Its run is
  # recorded like every other, and a refusal in it stops the next hour's
  # portion, not this entry's exit status.
  def read_for_stock(supplier, run, slice)
    portion = Synchronization::StockListings.after_sync(supplier, run, walk: slice) or return
    puts format("%-10s for the stock %-11s read=%d failed=%d refused=%d left=%d", supplier.slug, portion.outcome, portion.read, portion.failed, portion.refused, portion.left)
  rescue StandardError => e
    EventLog.error("stock.listings_crashed", supplier: supplier.slug, error: e.class.name, backtrace: e.backtrace&.first(5))
    puts format("%-10s for the stock ! %s: no listing was read", supplier.slug, e.class.name)
  end

  # A portion of the cards' pictures, in the minutes the walk and the
  # listings leave. A refusal in it is a run of its own and stops the next
  # portions, not this entry's exit status.
  def read_pictures(supplier, run, slice)
    portion = Synchronization::CardPictures.after_sync(supplier, run, walk: slice) or return
    puts format("%-10s pictures    %-11s read=%d failed=%d left=%d", supplier.slug, portion.outcome, portion.read, portion.failed, portion.left)
  rescue StandardError => e
    EventLog.error("card_pictures.crashed", supplier: supplier.slug, error: e.class.name, backtrace: e.backtrace&.first(5))
    puts format("%-10s pictures    ! %s: the portion ended", supplier.slug, e.class.name)
  end

  def walk_action
    asked = { "START" => ENV["START"], "STOP" => ENV["STOP"], "RESUME" => ENV["RESUME"] }.compact_blank
    abort "Give one of START=yes, STOP=yes and RESUME=yes, not #{asked.keys.join(' and ')}." if asked.size > 1
    action, word = asked.first
    abort "#{action}=yes is the word: #{action}=#{word} does nothing." if action && word != "yes"
    action&.downcase
  end

  # The suppliers the task speaks of: the one named, active or not (a walk of
  # a deactivated supplier can still be stopped and looked at); without a
  # name, the active ones and any other that has an unfinished walk.
  def walk_suppliers(slug)
    scope = slug.present? ? Supplier.where(slug: slug) : Supplier.where(active: true).or(Supplier.where(id: CatalogWalk.unfinished.select(:supplier_id)))
    suppliers = scope.order(:id).to_a
    abort "No supplier#{" with slug #{slug.inspect}" if slug.present?} found. Run bin/rails db:seed first." if suppliers.empty?
    suppliers
  end

  # How a word of the task is given: here, and on Heroku, where both words
  # go into one -e (a second -e is refused).
  def walk_words(supplier, word)
    "#{word}=yes BY=<who> (on Heroku: heroku run -e '#{word}=yes;BY=<who>' -- bin/rails \"suppliers:catalogue[#{supplier.slug}]\")"
  end

  def print_walk(supplier)
    walk = CatalogWalk.latest_for(supplier)
    return puts("#{supplier.slug}: no walk of the catalogue yet. #{walk_words(supplier, 'START')} opens one.") if walk.nil?

    time = ->(value) { value&.utc&.iso8601 || "-" }
    puts "#{supplier.slug}: walk ##{walk.id} #{walk.status}, started #{time.call(walk.started_at)} at #{walk.start_url}"
    puts "  pages read: #{walk.pages_read} in #{walk.slices} slices (#{walk.restarts} began at the first page again), last #{time.call(walk.last_read_at)}"
    puts "  cards: #{walk.cards_seen}#{" of #{walk.stated_total} the catalogue states" if walk.stated_total}, lowest ID #{walk.lowest_id || '-'}#{", not kept (no ID could be read) #{walk.cards_not_kept}" if walk.cards_not_kept.positive?}"
    puts "  waits until #{time.call(walk.waits_until)}: the supplier limited the rate" if walk.open? && walk.waiting?
    puts "  last error: #{walk.last_error} at #{time.call(walk.last_error_at)}" if walk.last_error
    case walk.status
    when "open"
      puts "  The hourly suppliers:sync reads it on after its own run: up to #{Synchronization::CatalogueWalk::SLICE.in_minutes.to_i} minutes, never past minute #{Synchronization::CatalogueWalk::LAST_MINUTE}."
      puts "  #{supplier.slug} is not an active supplier: nothing reads it on. #{walk_words(supplier, 'STOP')} ends it." unless supplier.active
    when "blocked" then puts "  Blocked since #{time.call(walk.blocked_at)}: nothing is read until #{walk_words(supplier, 'RESUME')}, once the reason is known."
    when "stopped" then puts "  Stopped #{time.call(walk.stopped_at)}."
    when "complete"
      puts "  Complete #{time.call(walk.completed_at)}. Known listings read lately that it did not see: #{walk.known_not_seen}. " \
           "Cards dated later than a card with a higher ID: #{walk.dates_out_of_order}."
      puts "  It cannot bear \"not on the catalogue\": #{walk.stated_total ? 'it read cards it could not keep' : 'no page said how many listings the catalogue has'}." unless walk.bears_absence?
    end
    complete = CatalogWalk.latest_complete_for(supplier)
    puts "  latest complete walk: ##{complete.id}, #{time.call(complete.completed_at)}" if complete && complete != walk
    basis = CatalogWalk.absence_basis(supplier)
    puts "  \"Not on the catalogue\" can#{basis ? '' : 'not'} be said: #{basis ? 'two' : 'not two'} complete walks of the last #{CatalogWalk::CURRENT_FOR.in_days.to_i} days " \
         "that began at the same address, were told how many listings there are and kept every card#{'; and only of a listing known before the older of them began' if basis}."
  end

  desc "Incremental synchronisation (all active suppliers, or one: suppliers:sync[fnc])"
  task :sync, [ :slug ] => :environment do |_, args|
    mode = (ENV["PAGES"].present? || ENV["UNTIL"].present?) ? "initial" : "incremental"
    run_sync(args[:slug], mode, walk: mode == "incremental")
  end

  desc "Initial synchronisation with an explicit boundary: PAGES=<n> or UNTIL=<external id or product URL>"
  task :initial_sync, [ :slug ] => :environment do |_, args|
    abort "Specify PAGES=<number of catalog pages> or UNTIL=<external id or product URL>." if ENV["PAGES"].blank? && ENV["UNTIL"].blank?
    run_sync(args[:slug], "initial")
  end

  desc "Re-check a batch of existing products for changes (REFRESH_BATCH_SIZE)"
  task :refresh_existing, [ :slug ] => :environment do |_, args|
    run_sync(args[:slug], "refresh")
  end

  desc "Retry products whose extraction failed (FORCE=1 ignores the failure limit)"
  task :retry_failed, [ :slug ] => :environment do |_, args|
    run_sync(args[:slug], "retry")
  end

  desc "Import a single product by its supplier URL"
  task :import, [ :url ] => :environment do |_, args|
    result = Synchronization::ManualImport.new(args[:url]).call
    outcome = Synchronization::ProductSync.new(supplier: result.supplier).call(result.product)
    product = outcome.product.reload
    puts "#{outcome.outcome}: ##{product.id} #{product.title} (status #{product.extraction_status})"
    product.warnings.each { |warning| puts "  - [#{warning['severity']}] #{warning['code']}: #{warning['message']}" }
    abort "  ! #{outcome.error.message}" if outcome.failed?
  rescue Suppliers::UnsupportedUrlError, Http::Error => e
    abort "Import refused: #{e.message}"
  end

  desc "Date the listings the app has by their first picture, from the stored addresses: no request; may be repeated"
  task picture_dates: :environment do
    result = Synchronization::FirstPicture.backfill
    puts "Listings: #{result.listings}. With the date of their first picture: #{result.dated} (#{result.written} written now), without one: #{result.undated}."
    puts "Older at the supplier when the app first saw them: #{result.old_at_first_sight}."
  end

  desc "The walk of the whole catalogue, cards only: where it stands; START=yes, STOP=yes or RESUME=yes with BY=<who>"
  task :catalogue, [ :slug ] => :environment do |_, args|
    action = walk_action
    suppliers = walk_suppliers(args[:slug])
    if action
      abort "Name the supplier: bin/rails \"suppliers:catalogue[<slug>]\" #{action.upcase}=yes BY=<who>." if suppliers.size > 1
      supplier = suppliers.first
      begin
        if action == "start"
          CatalogWalk.start!(supplier, by: ENV["BY"])
        else
          walk = CatalogWalk.unfinished_for(supplier) or raise CatalogWalk::Refused, "No walk of #{supplier.slug} is unfinished."
          action == "stop" ? walk.stop!(by: ENV["BY"]) : walk.resume!(by: ENV["BY"])
        end
      rescue CatalogWalk::Refused => e
        abort "Refused: #{e.message}"
      end
    end
    suppliers.each { |supplier| print_walk(supplier) }
  end

  desc "Show suppliers, checkpoints and the latest runs"
  task status: :environment do
    Supplier.order(:id).each do |supplier|
      checkpoint = supplier.checkpoint
      puts "#{supplier.slug} (#{supplier.name}) active=#{supplier.active} robots_policy=#{supplier.robots_policy}"
      puts "  products: #{supplier.products.count} (pending #{supplier.products.pending.count}, failed #{supplier.products.failed.count})"
      puts "  last successful sync: #{supplier.last_successful_sync_at&.iso8601 || 'never'}"
      puts "  checkpoint: #{checkpoint.present? ? "completed #{checkpoint.completed_at.iso8601}, newest #{checkpoint.data['newest_identity']}" : 'none'}"
      supplier.sync_runs.recent.limit(5).each do |run|
        puts "  run ##{run.id} #{run.started_at.iso8601} #{run.mode} #{run.status} created=#{run.products_created} failed=#{run.products_failed}"
      end
    end
  end
end

namespace :admin do
  desc "Create or update an admin user: bin/rails admin:create EMAIL=you@example.com PASSWORD=..."
  task create: :environment do
    email = ENV["EMAIL"].presence || ENV["ADMIN_EMAIL"].presence
    password = ENV["PASSWORD"].presence || ENV["ADMIN_PASSWORD"].presence
    abort "Set EMAIL and PASSWORD (at least #{AdminUser::MIN_PASSWORD_LENGTH} characters)." if email.blank? || password.blank?

    user = AdminUser.find_or_initialize_by(email: email.strip.downcase)
    user.password = password
    user.save!
    user.sessions.destroy_all
    puts "Admin user #{user.email} saved."
  end
end
