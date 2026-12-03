module FeedMcp
  # A problem with a tool call's arguments. The message is shown to the model,
  # so it says what to do differently and contains nothing internal.
  class ToolError < StandardError; end
end
