module Imports
  # The steps of the preparation, in the order Imports::Pipeline runs them.
  # A step reads the supplier's listing and what earlier steps prepared,
  # writes its part of the prepared product, and reports what a person
  # should know.
  module Steps
    # review:    reasons a person has to look at the product before it is offered
    # exclusion: reasons the product is not imported at all; the preparation ends
    # notes:     things worth knowing that stand in nobody's way
    Outcome = Data.define(:details, :review, :exclusion, :notes) do
      def initialize(details: {}, review: [], exclusion: [], notes: []) = super

      def to_h
        { "details" => details, "review" => review.map(&:to_h), "exclusion" => exclusion.map(&:to_h), "notes" => notes.map(&:to_h) }
      end
    end

    class Base
      class << self
        attr_reader :step_name

        def step(name) = @step_name = name.to_s
        def requires(*names) = @required = names.map(&:to_s)
        def required = @required || []
      end

      attr_reader :context

      delegate :prepared, :product, to: :context

      def initialize(context)
        @context = context
      end

      # The digest of everything the step reads. While it stays the same, a
      # step that succeeded is not run again.
      def fingerprint = @fingerprint ||= Fingerprint.digest(input)

      # The digests of the present input in each shape it can take, for a
      # step whose input has a part only at times (WriteDescription): a
      # record taken in any of them holds (Imports::Pipeline). Most steps
      # have one shape and name none.
      def alternate_fingerprints = []

      private

      def outcome(**parts) = Outcome.new(**parts)
      def reason(code, detail = nil) = Reason.new(code: code, detail: detail)
    end
  end
end
