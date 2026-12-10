require "digest"

# The import layer's use of a model API (docs/AI.md). A model does visual,
# linguistic and semantic work here and nothing else: it is asked one small
# question with a fixed answer schema, and deterministic code decides what
# happens with the answer. Nothing a model returns is written into the
# supplier tables.
#
# Every call goes through Ai::Client: result cache, budget, price list, cost
# record. Texts and images that come from a supplier are data inside a
# request, never instructions.
module Ai
  PROVIDER = "openai".freeze

  class Error < StandardError; end
  # No API key in the environment.
  class NotConfiguredError < Error; end
  # The price list has no entry for the model, so its cost cannot be limited.
  class UnknownPriceError < Error; end

  # A spending limit would be exceeded. The request was not sent.
  class BudgetExceededError < Error
    attr_reader :limit

    def initialize(message = nil, limit: nil)
      super(message)
      @limit = limit
    end
  end

  # The provider did not deliver a usable answer.
  class ProviderError < Error
    attr_reader :status, :code, :retry_after, :usage, :request_id

    def initialize(message = nil, status: nil, code: nil, retryable: false, retry_after: nil, usage: nil, request_id: nil)
      super(message)
      @status = status
      @code = code
      @retryable = retryable
      @retry_after = retry_after
      @usage = usage
      @request_id = request_id
    end

    def retryable? = @retryable
  end

  # The key was rejected. Never retried.
  class AuthenticationError < ProviderError; end
  # Credit or a spending limit at the provider is exhausted. Never retried.
  class QuotaError < ProviderError; end
  # The answer was cut off (token limit) or is not what the schema promises.
  # It was billed, so the error carries the usage.
  class UnusableAnswerError < ProviderError; end

  TextPart = Data.define(:text)

  # A picture in a request.
  #
  # identity names what the picture shows (the hashes of the source images
  # and how they were arranged), not the bytes of this particular encoding:
  # the same sheet built twice must be recognised as the same question.
  #
  # The file can be given directly, or by a block that produces it (anything
  # with path, width and height). The block runs only when the request is
  # really sent: a question that is answered from the cache needs no file,
  # and so no download from the supplier.
  class ImagePart
    attr_reader :identity, :detail, :media_type

    def initialize(identity:, detail: "high", media_type: "image/jpeg", path: nil, width: nil, height: nil, &loader)
      raise ArgumentError, "an image part needs a file or a block that produces one" unless loader || (path && width && height)

      @identity = identity
      @detail = detail
      @media_type = media_type
      @file = Source.new(path: path, width: width, height: height) unless loader
      @loader = loader
    end

    Source = Data.define(:path, :width, :height)

    def path = file.path
    def width = file.width
    def height = file.height
    def loaded? = !@file.nil?

    private

    def file = @file ||= @loader.call
  end

  # Token counts as the provider reported them. cached and cache_write are
  # parts of input, reasoning is part of output.
  Usage = Data.define(:input_tokens, :cached_input_tokens, :cache_write_tokens, :output_tokens, :reasoning_tokens, :raw) do
    def self.from_counts(input: 0, cached: 0, cache_write: 0, output: 0, reasoning: 0)
      new(input_tokens: input, cached_input_tokens: cached, cache_write_tokens: cache_write, output_tokens: output,
          reasoning_tokens: reasoning, raw: {})
    end
  end

  # What a provider answered: the parsed JSON object, or the refusal text.
  Response = Data.define(:output, :refusal, :usage, :request_id) do
    def refused? = !refusal.nil?
  end
end
