# How many statements a block sends to the database, leaving out schema
# lookups, transaction statements and answers from the query cache: for specs
# that a page reads its rows with a fixed number of queries, not one per row.
module QueryHelpers
  def count_queries(&block)
    count = 0
    counter = lambda do |*, payload|
      count += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end

  # The same, as the texts of the statements, without the two readings that
  # are deliberately asked anew at every use: a setting (FeedSettings) and the
  # version of the shop's references (Shopify::References.latest).
  def statements(&block)
    found = []
    note = lambda do |*, payload|
      next if payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])

      found << payload[:sql] unless payload[:sql].match?(/FROM "(?:settings|shop_references)"/)
    end
    ActiveSupport::Notifications.subscribed(note, "sql.active_record", &block)
    found
  end
end

RSpec.configure { |config| config.include QueryHelpers }
