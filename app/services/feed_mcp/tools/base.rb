module FeedMcp
  module Tools
    # Shared behaviour of the feed's tools: every tool only reads, answers with
    # the same data as structured content and as JSON text, and reports a
    # problem with the request as a tool error the model can act on.
    class Base < MCP::Tool
      READ_ONLY = { read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false }.freeze

      NULLABLE_STRING = { type: %w[string null] }.freeze
      NULLABLE_INTEGER = { type: %w[integer null] }.freeze
      NULLABLE_TIMESTAMP = { type: %w[string null], format: "date-time" }.freeze
      NULLABLE_MONEY = { type: %w[string null], pattern: '^\d+\.\d{2}$', description: "Decimal string such as \"609.00\", never a float. Null when unknown." }.freeze
      # products.first_picture_at, in every tool that delivers it.
      FIRST_PICTURE = "When the listing's first picture was uploaded, read from the picture's address. Not a publication date: the supplier states none. " \
                      "Null when no address says it.".freeze
      NULLABLE_OBJECT = { type: %w[object null] }.freeze

      class << self
        def read_only(title)
          annotations(**READ_ONLY, title: title)
        end

        def call(server_context: nil, **arguments)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          data = run(**arguments.compact)
          log(server_context, started, outcome: "ok")
          MCP::Tool::Response.new([ { type: "text", text: JSON.generate(data) } ], structured_content: data)
        rescue ToolError => e
          log(server_context, started, outcome: "error")
          MCP::Tool::Response.new([ { type: "text", text: e.message } ], error: true)
        end

        private

        def log(server_context, started, outcome:)
          duration = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
          EventLog.info("mcp.tool_call", tool: tool_name, outcome: outcome, duration_ms: duration,
                                         client: server_context&.auth_info&.client_id)
        end

        def supplier!(slug)
          return nil if slug.blank?

          Supplier.find_by(slug: slug.to_s.strip.downcase) or
            raise ToolError, "Unknown supplier. Known suppliers: #{Supplier.order(:slug).pluck(:slug).join(', ')}."
        end

        def timestamp(time)
          time&.utc&.iso8601
        end
      end
    end
  end
end
