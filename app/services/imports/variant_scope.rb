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
  # "extra_figures", "extra_parts", "lighting", "exceeds", "certainty" }, for
  # the values of the option that are no combination.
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
    # How a version is known; "remaining" only for the other of two.
    IDENTIFIED = %w[label words remaining].freeze
    SURE = "high".freeze
    COUNTS = (2..3)

    # kind: :tiers (order: the values from the plainest to the richest),
    # :level (every scope fact the same, nothing contains another) or
    # :not_told. reason: why not told, a sentence for the note.
    Verdict = Data.define(:kind, :order, :reason) do
      def told? = kind != :not_told
      def tiers? = kind == :tiers
      def level? = kind == :level
    end

    def self.call(versions) = new(versions).verdict

    def initialize(versions)
      @versions = versions
    end

    def verdict
      return not_told("there are #{@versions.size} versions to compare, not two or three") unless COUNTS.cover?(@versions.size)

      unknown = told_fault
      return not_told(unknown) if unknown

      if level?
        Verdict.new(kind: :level, order: [], reason: nil)
      elsif (order = chain)
        Verdict.new(kind: :tiers, order: order.map { |version| version["value"] }, reason: nil)
      else
        not_told("the versions are not of strictly increasing scope, or what the photos show and the order the model stated disagree")
      end
    end

    private

    def not_told(reason) = Verdict.new(kind: :not_told, order: [], reason: reason)

    # Every version is shown, known and sure (check 14).
    def told_fault
      return "a version is in no photo" if @versions.any? { |version| Array(version["photos"]).empty? }
      return "the photos do not say which version is which" unless @versions.all? { |version| IDENTIFIED.include?(version["identified_by"]) }

      remaining = @versions.count { |version| version["identified_by"] == "remaining" }
      return "the photos do not say which version is which" if remaining > 1 || (remaining == 1 && @versions.size != 2)
      return "the photos do not show what a version contains" if @versions.any? { |version| FACTS.any? { |fact| rank(version, fact).nil? } }

      "the model was not sure of what the photos show" unless @versions.all? { |version| version["certainty"] == SURE }
    end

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
