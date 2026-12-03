module FeedMcp
  # The MCP server definition: three read-only tools and nothing else (no
  # prompts, no resources, no sampling).
  module Server
    TOOLS = [ Tools::ListProductChanges, Tools::GetProduct, Tools::GetSyncStatus ].freeze

    INSTRUCTIONS = <<~TEXT.squish.freeze
      Read-only product feed of HandsomeCake's suppliers. Typical run: call
      list_product_changes to learn which products are new or changed since the
      previous run, then get_product for each product you need in full. Keep the
      returned next_cursor and pass it as `cursor` on the following run; it is
      returned on every page, also when nothing changed. A product can show up
      again when it changes again. Prices are decimal strings in the stated
      currency. A null value means the supplier did not state it: never guess
      or fill it in. Image URLs point to the supplier's own CDN in gallery
      order. These tools cannot change data or start a synchronisation.
    TEXT

    module_function

    def build
      MCP::Server.new(
        name: SERVER_NAME,
        title: SERVER_TITLE,
        version: SERVER_VERSION,
        instructions: INSTRUCTIONS,
        tools: TOOLS,
        # Tools only, and the list never changes while the application runs.
        capabilities: { tools: {} },
        configuration: MCP::Configuration.new(exception_reporter: method(:report))
      )
    end

    # The protocol answers the client with a generic error; the cause goes to
    # the application log, without the request (it may carry arguments).
    def report(exception, _context)
      EventLog.error("mcp.error", error: exception.class.name, message: exception.message.to_s.truncate(300))
    end
  end
end
