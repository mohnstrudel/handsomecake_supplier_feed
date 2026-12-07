require "strscan"

module Shopify
  # What kind of operations a GraphQL document contains, read without a
  # GraphQL library. It serves one purpose: a read-only client must be able
  # to say "this would write" before anything is sent.
  #
  # Only the top level of the document counts: a field or an argument that
  # happens to be called "mutation", or the word inside a string or a
  # comment, is not an operation.
  module Document
    OPERATIONS = %w[query mutation subscription].freeze
    COMMENT = /#[^\n]*/
    BLOCK_STRING = /"""(?:\\"""|[^"]|"(?!""))*"""/m
    STRING = /"(?:\\.|[^"\\\n])*"/
    WORD = /[A-Za-z_][A-Za-z0-9_]*/

    module_function

    # The operation types in the document, in order: [ "query" ].
    def operations(document)
      found = []
      depth = 0
      # The keyword a top-level selection set belongs to, if one came before it.
      keyword = nil

      tokens(document.to_s) do |token|
        case token
        when "{"
          # A selection set without a keyword in front of it is a query.
          found << "query" if depth.zero? && keyword.nil?
          keyword = nil if depth.zero?
          depth += 1
        when "}" then depth -= 1
        else
          next unless depth.zero? && keyword.nil?

          found << token if OPERATIONS.include?(token)
          keyword = token if OPERATIONS.include?(token) || token == "fragment"
        end
      end
      found
    end

    # True only for a document that contains queries and nothing else. An
    # empty or unreadable document is not read-only: it is refused.
    def read_only?(document)
      operations = operations(document)
      operations.any? && operations.all?("query")
    end

    # The name of the first operation, for a log line: "InspectShop".
    def name(document)
      document.to_s[/\A\s*(?:#[^\n]*\n\s*)*(?:query|mutation|subscription)\s+([A-Za-z_][A-Za-z0-9_]*)/, 1]
    end

    # Yields braces and words, skipping comments, strings and everything
    # inside parentheses (variable definitions and arguments).
    def tokens(text)
      scanner = StringScanner.new(text)
      parentheses = 0
      until scanner.eos?
        if scanner.skip(COMMENT) || scanner.skip(BLOCK_STRING) || scanner.skip(STRING)
          next
        elsif scanner.skip(/\(/) then parentheses += 1
        elsif scanner.skip(/\)/) then parentheses -= 1
        elsif (token = scanner.scan(/[{}]/) || scanner.scan(WORD))
          yield token if parentheses.zero?
        else
          scanner.getch
        end
      end
    end
  end
end
