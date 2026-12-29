module Imports
  module Successors
    # Whether the code joins a new listing into a product of the shop by
    # itself (owner, 2026-12-13, on #20 and #68). A pure function: it joins
    # only when all of these hold, and names those that fail.
    #
    # * the new listing has exactly one candidate, and that product exactly
    #   one successor (Rule);
    # * the pair is complete (Rule::Candidate#complete?);
    # * no title leaves a word the other lacks (Titles::Result#differs?): a
    #   person decides then, whatever the photos or the model say
    #   (title_differs);
    # * where the old listing was no pre-order, the title carries and at
    #   least one photo agrees, identical or similar (title_and_photo_needed;
    #   owner, 2026-12-13: "if a photo matches, it is the same figure");
    # * no word of a person on "Shop inventory" speaks against it (against:
    #   TakenIn#against; for a product taken in for its stock, #170);
    # * one kind of evidence carries. The first that does is what the join
    #   rests on (carried_by):
    #   0. same_title: the title carries (Titles), no answer of the model on
    #      the row says anything but a "yes" without a difference, and, for
    #      a listing that was no pre-order, at least one photo agrees;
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
    # condition, not the verdict's. Without a title the verdict is #20's.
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
      # answer: the model's answer on the row (CompareListings::Result#to_h),
      # or nil; title: a Titles::Result, or nil; pre_order: whether the old
      # listing is known as a pre-order (Rule::Candidate#pre_order?);
      # against: codes of what a person said against the pair.
      def call(candidates:, successors:, complete:, evidence:, answer:, title: nil, pre_order: true, against: [])
        carrier = carrier(evidence, answer, title, pre_order)
        reasons = []
        reasons << "several_candidates" unless candidates == 1
        reasons << "several_successors" unless successors == 1
        reasons << "incomplete" unless complete
        reasons.concat(against)
        reasons.concat(missing(evidence, answer)) unless carrier
        if title&.differs?
          reasons << "title_differs"
        elsif !pre_order && !(title&.carries? && photo_agrees?(evidence))
          reasons << "title_and_photo_needed"
        end
        Result.new(carrier: carrier, reasons: reasons)
      end

      def carrier(evidence, answer, title = nil, pre_order = true)
        return "same_title" if title&.carries? && !doubt?(answer) && (pre_order || photo_agrees?(evidence))
        return "identical_photos" if evidence.identical_count >= Evidence::SAME_FILES
        return "similar_photos" if evidence.identical_count + evidence.similar_count >= Evidence::ALIKE && !doubt?(answer)

        "model" if model_carries?(answer)
      end

      def answered?(answer) = answer.is_a?(Hash) && answer["result"] == "answered"

      # At least one identical or similar pair of photos.
      def photo_agrees?(evidence) = evidence.identical_count + evidence.similar_count >= 1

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
        # A product taken in for its stock has the shop's pictures, and no photo a model may be shown.
        if evidence.from_shop
          reasons << "shop_pictures_unread" if evidence.old_photos.none?(&:print)
          reasons << "no_photos" if evidence.new_photos.empty?
          return reasons << "not_asked"
        end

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
