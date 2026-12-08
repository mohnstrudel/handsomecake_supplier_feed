# The import layer's preparation of products: from what a supplier states
# and what a model recognised to what the shop will offer. Everything here
# is deterministic; the model work it builds on lives in Ai.
#
# See docs/IMPORT.md.
module Imports
  class Error < StandardError; end

  # A step cannot run now and is tried again on the next run: a budget is
  # used up, a setting is off, a rate is missing.
  class Blocked < Error
    attr_reader :reason

    def initialize(reason, message = nil)
      @reason = reason.to_s
      super(message || @reason)
    end
  end

  # Another process is working on the prepared product right now.
  class Busy < Error; end

  # Something a step found out about a product, for a person:
  #   Reason.new("sku_collision", "also the SKU of prepared product 12")
  Reason = Data.define(:code, :detail) do
    def initialize(code:, detail: nil) = super(code: code.to_s, detail: detail&.to_s)
    def to_h = { "code" => code, "detail" => detail }.compact
  end
end
