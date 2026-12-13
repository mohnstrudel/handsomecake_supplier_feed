module Imports
  module Successors
    # Whether the code joins a new listing into a product of the shop by
    # itself (owner, 2026-12-13, both decisions). A pure function: it joins
    # only when all of these hold, and names those that fail.
    #
    # * the new listing has exactly one candidate, and that product exactly
    #   one successor (Rule);
    # * the pair is complete (Rule::Candidate#complete?);
    # * one kind of evidence carries. The first that does is what the join
    #   rests on (carried_by):
    #   1. identical_photos: at least Evidence::SAME_FILES identical files;
    #   2. similar_photos: identical and similar photos together at least
    #      Evidence::ALIKE, and no answer of the model on the row that says
    #      anything but a "yes" without a difference: a fingerprint written
    #      later does not overrule a doubt the model had;
    #   3. model: photos of both listings were shown, the answer is "yes",
    #      the likelihood at least MIN_LIKELIHOOD and no difference named.
    #
    # The likelihood is a further hurdle and never enough on its own. No
    # fingerprint, a refusal, a photo that could not be had and no answer
    # are never a join. The switch (IMPORT_JOIN_SUCCESSORS) is the step's
    # condition, not the verdict's.
    module Verdict
      MIN_LIKELIHOOD = 90

      # carrier: what the evidence carries, whatever else stands in the way
      # (what a join would rest on); reasons: why the code does not join.
      Result = Data.define(:carrier, :reasons) do
        def join? = carrier.present? && reasons.empty?
      end

      module_function

      # candidates: how many candidates the new listing has; successors: how
      # many successors the product has; evidence: an Evidence::Result;
      # answer: the model's answer on the row (CompareListings::Result#to_h), or nil.
      def call(candidates:, successors:, complete:, evidence:, answer:)
        carrier = carrier(evidence, answer)
        reasons = []
        reasons << "several_candidates" unless candidates == 1
        reasons << "several_successors" unless successors == 1
        reasons << "incomplete" unless complete
        reasons.concat(missing(evidence, answer)) unless carrier
        Result.new(carrier: carrier, reasons: reasons)
      end

      def carrier(evidence, answer)
        return "identical_photos" if evidence.identical_count >= Evidence::SAME_FILES
        return "similar_photos" if evidence.identical_count + evidence.similar_count >= Evidence::ALIKE && !doubt?(answer)

        "model" if model_carries?(answer)
      end

      def answered?(answer) = answer.is_a?(Hash) && answer["result"] == "answered"

      # An answer that says anything but "yes" without a difference.
      def doubt?(answer) = answered?(answer) && (answer["same_statue"] != "yes" || Array(answer["differences"]).any?)

      def model_carries?(answer)
        answered?(answer) && answer.dig("photos", "old").to_i.positive? && answer.dig("photos", "new").to_i.positive? &&
          answer["same_statue"] == "yes" && answer["likelihood"].is_a?(Integer) && answer["likelihood"] >= MIN_LIKELIHOOD &&
          Array(answer["differences"]).empty?
      end

      # Why no evidence carries.
      def missing(evidence, answer)
        reasons = [ "photos_do_not_carry" ]
        reasons << "no_photos" unless evidence.photos?
        reasons <<
          case answer && answer["result"]
          when nil then "not_compared"
          when "refused" then "comparison_refused"
          when "unavailable" then "photos_unavailable"
          else "comparison_doubts"
          end
        reasons
      end
    end
  end
end
