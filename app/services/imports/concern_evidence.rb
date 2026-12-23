module Imports
  # What version 3 of the product analysis changed about the concerns that
  # leave a listing to a person (#98): a free count, and both answers side by
  # side for the listings that were asked again. Reads the database and
  # nothing else: it asks no model, writes no row and queues no job.
  #
  #   evidence = Imports::ConcernEvidence.new
  #   evidence.counts        # => Counts(waiting: 21, alone: 15, earlier: 60, lost: 19, kept: 9, unanswered: 12, left: 20)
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
    # earlier:  listings whose latest answer of the earlier version names a
    #           concern; each is in exactly one of the four that follow
    # lost, kept: the present version answered, without a concern, or with one
    # unanswered: it has not answered yet: the listing is to be asked, or the
    #           second question waits (no budget, model work off), failed or
    #           was refused
    # left:     it is not asked again by itself: in the shop, excluded, held,
    #           its concern accepted, or nothing left to ask about (no
    #           approved photo any more, or not prepared)
    Counts = Data.define(:waiting, :alone, :earlier, :lost, :kept, :unanswered, :left)
    # One listing: the concerns before and after, and what the model said of
    # the versions.
    Comparison = Data.define(:product, :before, :after, :versions_seen) do
      def lost? = after.empty?
    end

    def counts
      waiting = waiting_products
      lost, kept = comparisons.partition(&:lost?)
      unanswered, left = (doubted.keys - present.keys).partition { |id| to_answer?(id) }
      Counts.new(
        waiting: waiting.size, alone: waiting.count { |prepared| prepared.open_review_reasons.one? },
        earlier: doubted.size, lost: lost.size, kept: kept.size, unanswered: unanswered.size, left: left.size
      )
    end

    def comparisons
      @comparisons ||= begin
        both = doubted.slice(*present.keys)
        Product.where(id: both.keys).order(:id).map do |product|
          answer = present[product.id]
          Comparison.new(product: product, before: concerns(both[product.id]), after: concerns(answer), versions_seen: answer["versions_seen"])
        end
      end
    end

    private

    def waiting_products
      PreparedProduct.where(hold: nil).where.missing(:shop_product).includes(:shop_product, :supplier_product).find_each
                     .select { |prepared| Steps::Analyze.waits_for_concern?(prepared) }
    end

    # Whether the present version is still to answer for a listing it has not
    # answered for. A second question that waits or failed leaves the step's
    # record without its reasons, so the concern is no longer among the
    # product's: the record's state says it. That holds for a product of the
    # shop too, whose analysis was due for another reason.
    def to_answer?(id)
      prepared_of(id).any? do |prepared|
        next false if prepared.held? || prepared.excluded?

        record = prepared.step(Steps::Analyze.step_name)
        Steps::Analyze.waits_for_concern?(prepared) || refused.include?(id) || !(record&.succeeded? || record&.skipped?)
      end
    end

    def prepared_of(id)
      @prepared_of ||= PreparedProductSource.where(role: "primary", product_id: doubted.keys - present.keys)
                                            .includes(prepared_product: %i[shop_product steps]).group_by(&:product_id)
      @prepared_of.fetch(id, []).map(&:prepared_product)
    end

    # The listings the earlier version named a concern of, with that answer.
    def doubted = @doubted ||= answers(EARLIER).select { |_id, output| concerns(output).any? }
    def present = @present ||= answers(Ai::Prompts::ProductAnalysis::VERSION)
    def refused = @refused ||= requests(Ai::Prompts::ProductAnalysis::VERSION).where(status: "refused").distinct.pluck(:product_id).to_set

    def requests(version)
      AiRequest.where(purpose: Ai::Prompts::ProductAnalysis::PURPOSE, prompt_version: version).where.not(product_id: nil)
    end

    # { product ID => its latest answer of that version }; a refusal is none.
    def answers(version)
      requests(version).where(status: %w[succeeded cached])
                       .joins("JOIN ai_results ON ai_results.fingerprint = ai_requests.fingerprint").order(:id)
                       .pluck(:product_id, "ai_results.output").select { |_id, output| output.is_a?(Hash) }.to_h
    end

    def concerns(output) = Array(output["concerns"]).filter_map { |concern| concern.to_s.squish.presence }
  end
end
