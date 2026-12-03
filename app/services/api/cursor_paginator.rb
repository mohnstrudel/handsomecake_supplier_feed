require "base64"

module Api
  # Keyset ("cursor") pagination over (order column, id).
  #
  # Unlike OFFSET paging, a cursor stays correct while rows are inserted, which
  # matters for a feed that grows at the head. The cursor is an opaque token
  # that encodes the position after the last returned row and the ordering it
  # belongs to; it cannot be reused with a different ordering.
  class CursorPaginator
    class InvalidCursor < StandardError; end

    Page = Data.define(:records, :next_cursor, :has_more, :limit)

    def initialize(scope, order_column:, limit:, cursor: nil, direction: :desc, table: nil)
      @scope = scope
      @column = order_column.to_s
      @limit = limit
      @cursor = cursor.presence
      @direction = direction.to_s == "asc" ? :asc : :desc
      raise ArgumentError, "#{scope.klass.name} has no column #{@column.inspect}" unless scope.klass.column_names.include?(@column)

      @table = Arel::Table.new(table || scope.klass.table_name)
    end

    def page
      relation = @scope.reorder(ordered(@table[@column]), ordered(@table[:id]))
      relation = relation.where.not(@column => nil)
      relation = after_cursor(relation) if @cursor

      rows = relation.limit(@limit + 1).to_a
      has_more = rows.size > @limit
      rows = rows.first(@limit)
      Page.new(records: rows, next_cursor: has_more ? encode(rows.last) : nil, has_more: has_more, limit: @limit)
    end

    private

    def ordered(attribute)
      @direction == :asc ? attribute.asc : attribute.desc
    end

    # Row comparison "(column, id) < (value, id)": one condition that a
    # composite index can answer.
    def after_cursor(relation)
      value, id = decode
      position = Arel::Nodes::Grouping.new([ @table[@column], @table[:id] ])
      cursor = Arel::Nodes::Grouping.new([ Arel::Nodes.build_quoted(value), Arel::Nodes.build_quoted(id) ])
      comparison = @direction == :desc ? Arel::Nodes::LessThan : Arel::Nodes::GreaterThan
      relation.where(comparison.new(position, cursor))
    end

    def encode(record)
      payload = { "o" => "#{@column}:#{@direction}", "v" => record.public_send(@column).utc.iso8601(6), "id" => record.id }
      Base64.urlsafe_encode64(JSON.generate(payload), padding: false)
    end

    def decode
      # "?cursor[]=x" arrives as an Array, "?cursor[o]=x" as a Hash.
      raise InvalidCursor unless @cursor.is_a?(String)

      payload = JSON.parse(Base64.urlsafe_decode64(@cursor))
      raise InvalidCursor unless payload.is_a?(Hash) && payload["o"] == "#{@column}:#{@direction}" && payload["id"].is_a?(Integer)

      [ Time.iso8601(payload["v"].to_s), payload["id"] ]
    rescue ArgumentError, JSON::ParserError
      raise InvalidCursor
    end
  end
end
