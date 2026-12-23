module Imports
  # What the photos of a listing say about the versions of one option, from
  # a model's description of each (Ai::Tasks::ReadVariantOptions, checked
  # there): told or not, and if told, whether the versions are tiers of
  # increasing scope or level (owner, 2026-12-15, #79; docs/IMPORT.md, "A
  # simpler and a richer version"). The model describes what each version
  # contains; it is never asked which is Regular, Deluxe or Exclusive. Code
  # reads that from the description, here. Pure: it reads the description
  # it is given and nothing else.
  #
  #   VariantScope.call(versions)   # => Verdict(kind: :tiers, order: [2, 1], …)
  #
  # A version: { "value", "photos", "identified_by", "base", "backdrop",
  # "extra_figures", "extra_parts", "lighting", "exceeds", "certainty",
  # "lines", "stated" }, for the values of the option that are no
  # combination. "stated": code found that a line of the supplier's
  # description the model named names the version (owner, 2026-12-21, #96;
  # Ai::Tasks::ReadVariantOptions, check 17), and only where the question
  # carried the description. A stated version is told where no photo
  # shows it; a stated version whose photos the model did not know by a
  # label, its words or the description counts as one in no photo, told
  # by its lines alone. Everything else of checks 14 to 16 stays.
  #
  # What a model names for versions of the same scope, a colour or an entry
  # of the shop's editions (owner, 2026-12-21, #101), is not read here:
  # Imports::VariantDifference reads it, on this verdict.
  class VariantScope
    # The scope facts and their order. Lighting is recorded and never counts
    # as more scope by itself (the owner's example: a statue sold once with
    # and once without lighting, the same base, is No LED / With LED).
    RANKS = {
      "base" => %w[none plain scenic],
      "backdrop" => %w[no yes],
      "extra_figures" => %w[no yes],
      "extra_parts" => %w[no yes]
    }.freeze
    FACTS = RANKS.keys.freeze
    UNCLEAR = "unclear".freeze
    # How a version is known; "remaining" only for the other of two, and
    # only where that one is known by a label, its words or the
    # description (ANCHORS), not merely stated.
    IDENTIFIED = %w[label words description remaining].freeze
    ANCHORS = %w[label words description].freeze
    SURE = "high".freeze
    COUNTS = (2..3)

    # kind: :tiers (order: the values from the plainest to the richest),
    # :level (every scope fact the same, nothing contains another) or
    # :not_told. reason: why not told, a sentence for the note. shown:
    # told, and every version is in a photo and known there, none by the
    # description's lines alone.
    Verdict = Data.define(:kind, :order, :reason, :shown) do
      def initialize(kind:, order: [], reason: nil, shown: false) = super
      def told? = kind != :not_told
      def tiers? = kind == :tiers
      def level? = kind == :level
    end

    # description: whether the question carried lines of the supplier's
    # description; the reasons then name both sources.
    def self.call(versions, description: false) = new(versions, description: description).verdict

    def initialize(versions, description: false)
      @versions = versions
      @description = description
    end

    def verdict
      return not_told("there are #{@versions.size} versions to compare, not two or three") unless COUNTS.cover?(@versions.size)

      unknown = told_fault
      return not_told(unknown) if unknown

      shown = @versions.all? { |version| shown?(version) }
      if level?
        Verdict.new(kind: :level, shown: shown)
      elsif (order = chain)
        Verdict.new(kind: :tiers, order: order.map { |version| version["value"] }, shown: shown)
      else
        not_told("the versions are not of strictly increasing scope, or what #{@description ? 'the photos and the description show' : 'the photos show'} and the order the model stated disagree")
      end
    end

    private

    def not_told(reason) = Verdict.new(kind: :not_told, reason: reason)

    # Every version is shown and known, or stated by the description, and
    # sure (check 14).
    def told_fault
      if @versions.any? { |version| Array(version["photos"]).empty? && !described?(version) }
        return @description ? "a version is in no photo, and no line of the description that names it says what it contains" : "a version is in no photo"
      end
      unknown = @description ? "neither the photos nor the description say which version is which" : "the photos do not say which version is which"
      return unknown unless @versions.all? { |version| shown?(version) || described?(version) }

      remaining = @versions.select { |version| version["identified_by"] == "remaining" }
      return unknown if remaining.size > 1
      return unknown if remaining.one? && (@versions.size != 2 || !anchored?((@versions - remaining).first))
      return "#{sources} do not show what a version contains" if @versions.any? { |version| FACTS.any? { |fact| rank(version, fact).nil? } }

      "the model was not sure of what #{sources} show" unless @versions.all? { |version| version["certainty"] == SURE }
    end

    # Stated by the description (check 17), where the question carried it:
    # a direct call without the description honours no "stated".
    def described?(version) = @description && version["stated"] == true

    # Known in the photos: by a label, its words, as the remaining one, or
    # by the description where a line states it.
    def identified?(version) = version["identified_by"] == "description" ? described?(version) : IDENTIFIED.include?(version["identified_by"])

    # In a photo, and known there.
    def shown?(version) = Array(version["photos"]).any? && identified?(version)

    # The other of two that "remaining" rests on is known by a label, its
    # words or the description, not merely stated.
    def anchored?(version) = ANCHORS.include?(version["identified_by"]) && identified?(version)
    def sources = @description ? "the photos and the description" : "the photos"

    def rank(version, fact) = RANKS.fetch(fact).index(version[fact])

    # Every scope fact the same, and no version contains another.
    def level?
      FACTS.all? { |fact| @versions.map { |version| rank(version, fact) }.uniq.one? } && @versions.all? { |version| Array(version["exceeds"]).empty? }
    end

    # The versions as a strict chain (check 15, 16): each next one at least
    # equal in every scope fact and greater in one, and the model's
    # "exceeds" stating the same order. Facts alone or "exceeds" alone are
    # not enough. nil where there is none.
    def chain
      @versions.permutation.detect { |order| strict?(order) && stated?(order) }
    end

    def strict?(order)
      order.each_cons(2).all? do |lower, higher|
        FACTS.all? { |fact| rank(higher, fact) >= rank(lower, fact) } && FACTS.any? { |fact| rank(higher, fact) > rank(lower, fact) }
      end
    end

    # What the model said each version contains, closed over its steps,
    # is exactly the order: a version contains every plainer one and no
    # richer one.
    def stated?(order)
      values = order.map { |version| version["value"] }
      stated = order.flat_map { |version| Array(version["exceeds"]).map { |other| [ version["value"], other ] } }
      return false unless stated.all? { |_value, other| values.include?(other) }

      closed = closure(stated)
      wanted = values.each_with_index.flat_map { |value, index| values.first(index).map { |lower| [ value, lower ] } }
      closed.sort == wanted.sort
    end

    def closure(pairs)
      result = pairs.uniq
      loop do
        added = result.flat_map { |high, middle| result.select { |from, _| from == middle }.map { |_, low| [ high, low ] } } - result
        return result if added.empty?

        result += added.uniq
      end
    end
  end
end
