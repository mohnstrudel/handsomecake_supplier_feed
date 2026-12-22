module Imports
  # What version 3 of the product analysis changed about the concerns that
  # leave a listing to a person (#98): a free count, and both answers side by
  # side for the listings that were asked again. Reads the database and
  # nothing else: it asks no model, writes no row and queues no job.
  #
  #   evidence = Imports::ConcernEvidence.new
  #   evidence.counts        # => Counts(waiting: 40, alone: 31, unasked: 12, compared: 28, lost: 19, kept: 9)
  #   evidence.comparisons   # => [Comparison(product: …, before: ["…"], after: [], versions_seen: "…"), …]
  #
  # The answers stay in ai_results by the fingerprint of their request;
  # ai_requests says which listing asked.
  class ConcernEvidence
    # The version of the question before #98.
    EARLIER = "2".freeze

    # waiting:  products not in the shop, neither excluded nor held, with a
    #           concern of the analysis nobody accepted
    #           (Steps::Analyze.waits_for_concern?)
    # alone:    of them, those with no other open reason
    # unasked:  of them, those the present version has not answered yet
    # compared: listings with a concern of the earlier version that the
    #           present version answered too
    # lost:     of these, the ones without a concern now; kept: with one
    Counts = Data.define(:waiting, :alone, :unasked, :compared, :lost, :kept)
    # One listing: the concerns before and after, and what the model said of
    # the versions.
    Comparison = Data.define(:product, :before, :after, :versions_seen) do
      def lost? = after.empty?
    end

    def counts
      waiting = waiting_products
      lost, kept = comparisons.partition(&:lost?)
      Counts.new(
        waiting: waiting.size, alone: waiting.count { |prepared| prepared.open_review_reasons.one? },
        unasked: waiting.count { |prepared| !present.key?(prepared.supplier_product&.id) },
        compared: comparisons.size, lost: lost.size, kept: kept.size
      )
    end

    def comparisons
      @comparisons ||= begin
        both = earlier.select { |id, output| concerns(output).any? && present.key?(id) }
        products = Product.where(id: both.keys).index_by(&:id)
        both.keys.sort.filter_map do |id|
          next unless products[id]

          Comparison.new(product: products[id], before: concerns(both[id]), after: concerns(present[id]), versions_seen: present[id]["versions_seen"])
        end
      end
    end

    private

    def waiting_products
      PreparedProduct.where(hold: nil).where.missing(:shop_product).includes(:shop_product, :supplier_product).find_each
                     .select { |prepared| Steps::Analyze.waits_for_concern?(prepared) }
    end

    def earlier = @earlier ||= answers(EARLIER)
    def present = @present ||= answers(Ai::Prompts::ProductAnalysis::VERSION)

    # { product ID => its latest answer of that version }; a refusal is none.
    def answers(version)
      AiRequest.where(purpose: Ai::Prompts::ProductAnalysis::PURPOSE, prompt_version: version, status: %w[succeeded cached]).where.not(product_id: nil)
               .joins("JOIN ai_results ON ai_results.fingerprint = ai_requests.fingerprint").order(:id)
               .pluck(:product_id, "ai_results.output").select { |_id, output| output.is_a?(Hash) }.to_h
    end

    def concerns(output) = Array(output["concerns"]).filter_map { |concern| concern.to_s.squish.presence }
  end
end
