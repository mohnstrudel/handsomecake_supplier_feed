# Where the app stands for stage 1 of the scheduled run (Ops::Check;
# docs/HEROKU_DEPLOYMENT.md, "Switching on stage 1").
#
#   heroku run bin/rails ops:check
#
# It reads the environment and the database only: no request, no change, no
# secret in its output. It decides nothing, so it always ends with status 0.
namespace :ops do
  desc "Where the app stands for stage 1 of the scheduled run: settings, Scheduler entries, jobs, images, the shop, the model, mail. " \
       "Reads the environment and the database only; sends nothing and prints no secret"
  task check: :environment do
    puts Ops::Check.new.call
  rescue StandardError => e
    # Only the class: a message could carry a part of a setting.
    puts "!!  ops:check stopped: #{e.class.name}. Nothing was changed."
  end
end
