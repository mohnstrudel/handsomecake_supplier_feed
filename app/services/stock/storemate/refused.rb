module Stock
  module Storemate
    # A file that is not taken, an upload that cannot be read now, or an
    # answer of StoreMate's API that is not taken. The message is a sentence
    # of this application, for the page or the task: it never holds a cell of
    # the file or a value of the answer (docs/SHOPIFY.md, "StoreMate's
    # export", "StoreMate over its API"). code: the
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
