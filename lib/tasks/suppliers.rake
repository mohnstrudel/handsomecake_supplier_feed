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

  def run_sync(slug, mode)
    trigger = ENV["DYNO"].to_s.start_with?("scheduler") ? "scheduler" : "cli"
    runs = sync_suppliers(slug).map do |supplier|
      run = Synchronization::Runner.new(supplier, mode: mode, trigger: trigger, options: sync_options).call
      puts format(
        "%-10s %-11s %-11s pages=%d discovered=%d created=%d updated=%d unchanged=%d failed=%d deferred=%d requests=%d %.1fs",
        supplier.slug, run.mode, run.status, run.pages_scanned, run.products_discovered, run.products_created,
        run.products_updated, run.products_unchanged, run.products_failed, run.products_deferred, run.requests_count,
        run.duration_ms.to_i / 1000.0
      )
      run.error_summary.first(5).each { |error| puts "  ! [#{error['scope']}] #{error['message']}" }
      run
    end
    # A non-zero exit makes failed scheduler runs visible in `heroku logs --process-type scheduler`.
    exit 1 if runs.any? { |run| %w[failed blocked].include?(run.status) }
  end

  desc "Incremental synchronisation (all active suppliers, or one: suppliers:sync[fnc])"
  task :sync, [ :slug ] => :environment do |_, args|
    mode = (ENV["PAGES"].present? || ENV["UNTIL"].present?) ? "initial" : "incremental"
    run_sync(args[:slug], mode)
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
