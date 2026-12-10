module Imports
  module Steps
    # Which franchise of the shop the product belongs to.
    #
    # First what is already known: the supplier's own statement and the
    # recognised name are looked up in the directory under all their
    # spellings, then the recognised characters. A model is asked only when
    # a name was recognised that the directory does not know
    # (Ai::Tasks::ResolveFranchise): is it one of ours under another name,
    # and if not, what is it called for short?
    #
    # A franchise the shop does not have yet is remembered as a proposal. A
    # product without a franchise, or with one nobody confirmed, is a case
    # for a person (Imports::State adds that reason).
    class FindFranchise < Base
      step "franchise"
      requires "analysis"

      def input
        {
          "listed" => product.franchise,
          "analysis" => prepared.analysis.to_h.slice("franchise", "franchise_confidence", "characters"),
          "locked" => prepared.locked?("franchise_id")
        }
      end

      def call
        return outcome(details: { "locked" => true }) if prepared.locked?("franchise_id")

        candidates = [ product.franchise, recognised ].filter_map { |name| name.to_s.squish.presence }.uniq
        known = candidates.filter_map { |name| directory.find(name) }.uniq
        franchise = known.first
        source = "directory" if franchise
        review = []
        # The supplier's statement is taken; that the model saw another
        # franchise of the shop is for a person to settle.
        review << reason("franchise_conflict", "The listing says #{product.franchise}, the model recognised #{recognised}.") if known.size > 1

        if franchise.nil? && candidates.empty?
          franchise = characters.filter_map { |name| directory.find_by_character(name) }.first
          source = "character" if franchise
        end

        if franchise.nil? && candidates.any?
          franchise, source, doubt = ask(recognised.presence || candidates.first)
          review << doubt if doubt
        end
        characters(%w[high]).each { |name| directory.add_character(franchise, name, origin: "model") } if franchise && review.empty?

        prepared.prepare(source == "model" ? "model" : "derived", franchise_id: franchise&.id)
        prepared.save!
        outcome(details: { "franchise" => franchise&.name, "source" => source }, review: review)
      end

      private

      def directory = context.directory
      def analysis = prepared.analysis.to_h

      # The name a model recognised, unless it said itself that it is unsure.
      def recognised
        analysis["franchise"] if analysis["franchise_confidence"] != "low"
      end

      def characters(confidence = %w[high medium])
        Array(analysis["characters"]).select { |character| confidence.include?(character["confidence"]) }.filter_map { |character| character["name"].presence }
      end

      # [ franchise or nil, source, a reason for a person or nil ]
      def ask(candidate)
        context.require_model!
        result = Ai::Tasks::ResolveFranchise.new(client: context.client).call(product, candidate: candidate, known: directory.names, characters: characters)

        if result.known?
          return [ nil, nil, reason("franchise_uncertain", "Possibly #{result.name}, recognised as #{candidate}.") ] if result.confidence == "low"

          franchise = directory.find(result.name)
          # Remembered, so that the same spelling needs no model next time.
          directory.add_alias(franchise, candidate) if franchise
          return [ franchise, "model", nil ]
        end

        # A short form the model is not sure of is not used.
        name = result.confidence == "low" ? candidate : result.name
        franchise = directory.register(
          name: name, official_name: candidate, origin: "model", status: "proposed", confidence: result.confidence,
          evidence: { "product_id" => product.id, "listed" => product.franchise, "recognised" => recognised }.compact
        )
        [ franchise, "model", nil ]
      end
    end
  end
end
