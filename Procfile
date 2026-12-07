web: bundle exec puma -C config/puma.rb
worker: bundle exec bin/jobs --mode async
release: bundle exec rails db:migrate db:seed
