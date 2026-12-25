module Imports
  # The steps of the preparation, in the order Imports::Pipeline runs them.
  # A step reads the supplier's listing and what earlier steps prepared,
  # writes its part of the prepared product, and reports what a person
  # should know.
  module Steps
    # review:    reasons a person has to look at the product before it is offered
    # exclusion: reasons the product is not imported at all; the preparation ends
    # notes:     things worth knowing that stand in nobody's way
    # stop:      reasons the preparation ends here until a person decided
    #            (Steps::CompareSuccessor); they count as review reasons that
    #            cannot be accepted, and the steps after it are skipped
    #
    # refused: the supplier refused access while the step worked, and the
    # step has a result all the same (ExplainVersions): the run ends after it
    # (AGENTS.md, rule 7). It is not stored.
    Outcome = Data.define(:details, :review, :exclusion, :notes, :stop, :refused) do
      def initialize(details: {}, review: [], exclusion: [], notes: [], stop: [], refused: false) = super

      def to_h
        result = { "details" => details, "review" => review.map(&:to_h), "exclusion" => exclusion.map(&:to_h), "notes" => notes.map(&:to_h) }
        stop.any? ? result.merge("stop" => stop.map(&:to_h)) : result
      end
    end

    class Base
      class << self
        attr_reader :step_name

        def step(name) = @step_name = name.to_s
        def requires(*names) = @required = names.map(&:to_s)
        def required = @required || []

        # A step whose block, failure or give-up never keeps its product
        # from ready (Imports::State): what it prepares has a fallback the
        # shop may take as it is. One step only, by the owner's word
        # (OrderImages: the supplier's order; owner, 2026-12-16, #80).
        def optional = @optional = true
        def optional? = @optional == true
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
      # have one shape and name none. A marker that is no digest may stand
      # here too: the record a migration wrote for a product prepared before
      # the step existed (OrderImages::BEFORE), which holds until a person's
      # decision resets it or a person runs the step.
      def alternate_fingerprints = []

      # Whether a record was taken for the step's present input, in the
      # shape it has now or in one that holds: what Imports::Pipeline asks
      # before it runs a step that succeeded.
      def recorded?(record) = [ fingerprint, *alternate_fingerprints ].include?(record.input_fingerprint)

      # What the step's record keeps of the run before while this one has no
      # result: the details an outcome replaces, and a run that is blocked,
      # fails or skips the step leaves standing (ProposeVariantValues: an open
      # doubt).
      def carried_details = {}

      private

      def outcome(**parts) = Outcome.new(**parts)
      def reason(code, detail = nil) = Reason.new(code: code, detail: detail)

      # The record of one of the product's steps, or nil: this one's own or
      # that of a step before it. In a survey the record the walk itself
      # goes by, so that asking many products costs no statement per product
      # and step (#151). In a run it is asked of the database at every use:
      # the pipeline writes the records through objects of its own, and what
      # the product has loaded may be older.
      def record_of(name) = context.records ? context.records[name] : prepared.steps.find_by(name: name)
    end
  end
end
