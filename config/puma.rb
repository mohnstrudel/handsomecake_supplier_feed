# Puma configuration (development and Heroku).
#
# Heroku guidance for Basic / Standard-1X dynos (512 MB): 1-2 worker processes
# with a small thread pool. Tune with WEB_CONCURRENCY and RAILS_MAX_THREADS.
# Each Puma thread may hold one database connection; config/database.yml sizes
# the pool from RAILS_MAX_THREADS plus headroom for in-process background jobs.

threads_count = Integer(ENV.fetch("RAILS_MAX_THREADS", 3))
threads threads_count, threads_count

# Heroku sets PORT.
port ENV.fetch("PORT", 3000)

environment ENV.fetch("RAILS_ENV") { ENV.fetch("RACK_ENV", "development") }

# Cluster mode only when asked for (production). 0 or unset = single process.
worker_count = Integer(ENV.fetch("WEB_CONCURRENCY", 0))
if worker_count.positive?
  workers worker_count
  preload_app!
end

# Allow `bin/rails restart`.
plugin :tmp_restart

pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
