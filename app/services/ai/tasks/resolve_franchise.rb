module Ai
  module Tasks
    # Maps a recognised franchise to the name the shop already uses for it.
    #
    # A name that is literally in the list needs no model, and neither does
    # a short name when the list is empty. A model is asked for the cases in
    # between, and for a long title, for which fans may have an established
    # short form. Its answer is accepted as a match only if it names an entry
    # that really is in the list.
    class ResolveFranchise
      # source: :exact (in the list), :matched (the model found it in the
      # list), :proposed (not in the list; name is a suggestion), :none.
      Result = Data.define(:name, :source, :confidence, :cached) do
        def known? = %i[exact matched].include?(source)
      end

      # From this many words on a title is long enough to have a short form.
      LONG_TITLE_WORDS = 4

      def initialize(client:, model: FeedSettings.ai_classification_model)
        @client = client
        @model = model
      end

      def call(product, candidate:, known:, characters: [])
        candidate = candidate.to_s.squish
        return Result.new(name: nil, source: :none, confidence: nil, cached: false) if candidate.empty?

        known = known.map { |name| name.to_s.squish }.reject(&:empty?).uniq
        exact = known.find { |name| name.casecmp?(candidate) }
        return Result.new(name: exact, source: :exact, confidence: "high", cached: false) if exact
        return Result.new(name: candidate, source: :proposed, confidence: nil, cached: false) if known.empty? && candidate.split.size < LONG_TITLE_WORDS

        request = Prompts::FranchiseResolution.request(candidate: candidate, known: known, title: product.original_title, characters: characters, model: @model)
        result = @client.call(request, product: product)
        return Result.new(name: candidate, source: :proposed, confidence: "low", cached: result.cached?) if result.refused?

        match = known.find { |name| name == result.output["match"].to_s.squish }
        return Result.new(name: match, source: :matched, confidence: result.output["confidence"], cached: result.cached?) if match

        proposed = result.output["short_name"].to_s.squish.presence || candidate
        Result.new(name: proposed, source: :proposed, confidence: result.output["confidence"], cached: result.cached?)
      end
    end
  end
end
