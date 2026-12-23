module Stock
  module Storemate
    # A file that is not taken, or an upload that cannot be read now. The
    # message is a sentence of this application, for the page: it never holds
    # a cell of the file (docs/SHOPIFY.md, "StoreMate's export"). code: the
    # case, for the log.
    class Refused < StandardError
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end
  end
end
