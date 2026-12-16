module Imports
  # The first two images of a new product in the shop (owner, 2026-12-15,
  # #80; docs/IMPORT.md, "The image order"): the first a large overview of
  # the whole statue, as centred as possible; the second, shown when a
  # customer hovers, a prominent detail, ideally the first a little closer.
  #
  # A model describes each approved photo (Ai::Tasks::DescribeFraming); this
  # rule chooses from what it described. Where no photo fits as first, or
  # the model was not sure, nothing is chosen and the supplier's order
  # stays: a wrong first image is worse than the supplier's.
  #
  # #arrange is the one reader of the shop's order: approved images only,
  # checked at every reading, the first and the second where they are
  # placed, the rest in the supplier's order.
  module ImageOrder
    # Part of the step's input: a change of the rule chooses again.
    VERSION = "1".freeze

    # What the model said about one photo, after the task's checks.
    # closer_view_of: the SHA-256 of the photo this one is a closer view of.
    Facts = Data.define(:kind, :framing, :position, :fill, :detail, :view, :closer_view_of, :confidence) do
      def statue? = kind == "statue"
      def low_part? = LOW_PARTS.include?(detail)
    end

    # One photo the rule chooses from, in the supplier's order. facts: nil
    # where the model said nothing usable about it.
    Photo = Data.define(:sha256, :visual_hash, :facts)

    # first and second: SHA-256 or nil; why_first and why_second: a few
    # words on what made them, for the note.
    Choice = Data.define(:first, :second, :why_first, :why_second) do
      def none? = first.nil? && second.nil?
    end

    # A foot, a leg or the base alone comes second only where the gallery
    # has nothing else (owner, 2026-12-15, decision 3).
    LOW_PARTS = %w[foot_leg base].freeze
    FILLS = %w[large medium small none].freeze

    # The first: a sure photo of the statue, in the first tier that has one.
    FIRST_TIERS = [
      [ "the whole statue, centred", ->(facts) { facts.framing == "whole" && facts.position == "centre" } ],
      [ "most of the statue, centred", ->(facts) { facts.framing == "most" && facts.position == "centre" } ],
      [ "the whole statue, off centre", ->(facts) { facts.framing == "whole" && %w[left right].include?(facts.position) } ]
    ].freeze
    SURE_FOR_FIRST = %w[high].freeze
    SURE_FOR_SECOND = %w[high medium].freeze

    module_function

    # photos: Photo, in the supplier's order. first and second: a place a
    # person set (SHA-256), which the rule keeps and chooses around.
    def choose(photos, first: nil, second: nil)
      chosen_first, why_first = first ? [ first, nil ] : choose_first(photos, taken: second)
      return Choice.new(first: nil, second: second, why_first: nil, why_second: nil) if chosen_first.nil?

      chosen_second, why_second = second ? [ second, nil ] : choose_second(photos, chosen_first)
      Choice.new(first: chosen_first, second: chosen_second, why_first: why_first, why_second: why_second)
    end

    # [SHA-256, why] or nil.
    def choose_first(photos, taken: nil)
      candidates = photos.select { |photo| photo.facts&.statue? && SURE_FOR_FIRST.include?(photo.facts.confidence) && photo.sha256 != taken }
      FIRST_TIERS.each do |why, fits|
        found = candidates.select { |photo| fits.call(photo.facts) }
        next if found.empty?

        # The larger statue first, then the supplier's order: the supplier's
        # first photo stays first wherever it is as good as any other.
        best = found.each_with_index.min_by { |photo, index| [ FILLS.index(photo.facts.fill) || FILLS.size, index ] }.first
        return [ best.sha256, why ]
      end
      nil
    end

    # [SHA-256, why] or nil. first: the SHA-256 of the first image, the
    # rule's or a person's.
    def choose_second(photos, first)
      lead = photos.find { |photo| photo.sha256 == first }
      candidates = photos.select do |photo|
        photo.facts&.statue? && SURE_FOR_SECOND.include?(photo.facts.confidence) && photo.sha256 != first && !same_photo?(photo, lead)
      end

      second_tiers(first, lead&.facts).each do |why, fits, rank|
        found = candidates.each_with_index.select { |photo, _index| fits.call(photo.facts) }
        next if found.empty?

        best = found.min_by { |photo, index| [ *rank.call(photo.facts), index ] }.first
        return [ best.sha256, why ]
      end
      nil
    end

    # [why, fits, rank within the tier]; the supplier's order comes last in
    # every tier.
    def second_tiers(first, lead)
      none = ->(_facts) { [] }
      [
        [ "a closer view of the first", ->(facts) { facts.closer_view_of == first && !facts.low_part? },
          ->(facts) { [ %w[most detail whole].index(facts.framing) || 3 ] } ],
        [ "the face or the upper body", ->(facts) { facts.detail == "face_upper_body" }, none ],
        [ "a detail", ->(facts) { %w[prop other].include?(facts.detail) }, none ],
        [ "another view of the statue", ->(facts) { %w[whole most].include?(facts.framing) && another_view?(facts, lead) },
          ->(facts) { [ facts.position == "centre" ? 0 : 1, FILLS.index(facts.fill) || FILLS.size ] } ],
        [ "another photo of the statue", ->(facts) { !facts.low_part? }, none ],
        [ "a close-up of a foot, a leg or the base", ->(facts) { facts.low_part? }, none ]
      ]
    end

    # Another side than the first's, where the first's side is known.
    def another_view?(facts, lead)
      return false if facts.view == "none"

      lead.nil? || facts.view != lead.view
    end

    # The same file, or the same photo saved again (Images::Fingerprint).
    # Without a fingerprint on both, only the file says so.
    def same_photo?(photo, lead)
      return false if lead.nil?
      return true if photo.sha256 == lead.sha256

      mine = Images::Fingerprint.parse(photo.visual_hash)
      theirs = Images::Fingerprint.parse(lead.visual_hash)
      mine && theirs ? mine.alike?(theirs) : false
    end

    # The shop's order of a gallery (PreparedImage, in the supplier's
    # order): the approved images only; the one whose file is placed first
    # at the front and the one placed second behind it; the rest in the
    # supplier's order. A place whose file no approved image has counts
    # for nothing. Without a first place the first approved image that is
    # not placed second leads, and the one placed second follows it: where
    # that is the supplier's first, the supplier's next one comes first.
    def arrange(images, first:, second:)
      approved = images.select(&:approved?)
      lead = first.present? ? approved.find { |image| image.sha256 == first } : nil
      follower = second.present? && second != first ? approved.find { |image| image.sha256 == second && !image.equal?(lead) } : nil
      rest = approved.reject { |image| image.equal?(lead) || image.equal?(follower) }
      head = lead ? [ lead ] : rest.shift(1)
      head + [ follower ].compact + rest
    end
  end
end
