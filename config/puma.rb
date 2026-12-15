# Puma configuration (development and Heroku).
#
# Heroku guidance for Basic / Standard-1X dynos (512 MB): 1-2 worker processes
# with a small thread pool. Tune with WEB_CONCURRENCY and RAILS_MAX_THREADS.
# Each Puma thread may hold one database connection; config/database.yml sizes
# the pool from RAILS_MAX_THREADS and JOB_THREADS.
#
# The four settings below are read through BootSettings: the value saved on the
# settings page, else the environment, else the default, once when the process
# starts (lib/boot_settings.rb).
require_relative "../lib/boot_settings"

threads_count = Integer(BootSettings.fetch("RAILS_MAX_THREADS", 3))
threads threads_count, threads_count

# Heroku sets PORT.
port ENV.fetch("PORT", 3000)

environment ENV.fetch("RAILS_ENV") { ENV.fetch("RACK_ENV", "development") }

# Cluster mode only when asked for (production). 0 or unset = single process.
worker_count = Integer(BootSettings.fetch("WEB_CONCURRENCY", 0))
if worker_count.positive?
  workers worker_count
  preload_app!
end

# Allow `bin/rails restart`.
plugin :tmp_restart

# Background jobs (Solid Queue) run inside this process unless a separate job
# process does it (`worker` in the Procfile): then set SOLID_QUEUE_IN_PUMA=false.
# They run as threads, not as forked processes, because a 512 MB dyno has no
# room for three more Ruby processes next to Puma.
if BootSettings.solid_queue_in_puma?
  plugin :solid_queue
  solid_queue_mode :async
end

pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
