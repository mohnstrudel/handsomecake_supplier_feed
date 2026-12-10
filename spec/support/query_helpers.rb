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
end

RSpec.configure { |config| config.include QueryHelpers }
