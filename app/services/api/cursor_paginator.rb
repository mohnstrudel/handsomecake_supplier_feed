require "base64"

module Api
  # Keyset ("cursor") pagination over (order column, id).
  #
  # Unlike OFFSET paging, a cursor stays correct while rows are inserted, which
  # matters for a feed that grows at the head. The cursor is an opaque token
  # that encodes the position after the last returned row and the ordering it
  # belongs to; it cannot be reused with a different ordering.
  #
  # `next_cursor` is nil on the last page. `resume_cursor` is never nil once a
  # position is known: it points behind the last returned row, or repeats the
  # cursor that was passed in when the page is empty. A consumer that polls for
  # news keeps it and continues from there on its next run.
  class CursorPaginator
    class InvalidCursor < StandardError; end

    Page = Data.define(:records, :next_cursor, :has_more, :limit, :resume_cursor)

    # A cursor for an arbitrary position: rows after (value, id) in the given
    # ordering follow it. With id 0 that is "everything from `value` on" when
    # ascending.
    def self.cursor_at(order_column:, value:, id: 0, direction: :desc)
      payload = { "o" => "#{order_column}:#{direction.to_s == 'asc' ? :asc : :desc}", "v" => value.utc.iso8601(6), "id" => id }
      Base64.urlsafe_encode64(JSON.generate(payload), padding: false)
    end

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
      last = rows.last && encode(rows.last)
      Page.new(records: rows, next_cursor: has_more ? last : nil, has_more: has_more, limit: @limit, resume_cursor: last || @cursor)
    end

    # The position the cursor stands for, as [Time, id]; nil without a cursor.
    def position
      @cursor && decode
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
      self.class.cursor_at(order_column: @column, value: record.public_send(@column), id: record.id, direction: @direction)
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
