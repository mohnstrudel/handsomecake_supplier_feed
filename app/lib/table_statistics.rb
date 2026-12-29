# The planner's statistics of a table whose rows were just replaced.
#
# PostgreSQL refreshes them by itself, but up to minutes later. Until then
# it takes the rows of a new reading, whose ID no statistic knows, for none
# or one, and plans for that: the page "Shop inventory" took two minutes
# instead of one second after a reading. Whoever replaces the rows of a table
# in bulk calls this last in the same transaction, so that nobody ever
# sees the new rows with the old statistics.
module TableStatistics
  def self.refresh!(model)
    model.with_connection { |connection| connection.execute("ANALYZE #{connection.quote_table_name(model.table_name)}") }
  end
end
