# The image work of the content review on this machine, without a model
# (Images::Check; docs/HEROKU_DEPLOYMENT.md, "Switching on stage 1").
#
#   bin/rails images:check PRODUCT=<supplier product ID>           # up to 6 approved images
#   bin/rails images:check PRODUCT=<supplier product ID> LIMIT=9
#
# Approved images of one listing only, from the supplier's image host only.
# Nothing is kept and nothing is recorded. The exit status is 1 when libvips
# cannot process an image, 0 otherwise.
namespace :images do
  desc "Fetch up to LIMIT (6) approved images of one listing, scale them and build a contact sheet in a temporary directory, " \
       "and say how long it took and the memory it needed: no model, nothing kept. PRODUCT=<supplier product ID> LIMIT=6"
  task check: :environment do
    id = ENV["PRODUCT"].to_s.strip
    limit = ENV["LIMIT"].to_s.strip.presence || Images::Check::DEFAULT_LIMIT.to_s
    unless id.match?(/\A\d+\z/) && limit.match?(/\A[1-9]\d*\z/)
      puts "Name one listing by its supplier product ID: bin/rails images:check PRODUCT=<id> [LIMIT=#{Images::Check::DEFAULT_LIMIT}]. " \
           "Nothing was fetched."
      next
    end

    result = Images::Check.new(product_id: id.to_i, limit: limit.to_i).call
    puts result.text
    exit 1 if result.libvips_failed?
  end
end
