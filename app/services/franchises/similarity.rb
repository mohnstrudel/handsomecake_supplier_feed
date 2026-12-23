module Franchises
  # Whether two names are one franchise, or only alike (#115). The same
  # name is the shop's entry and is linked; a similar name is shown to the
  # person before anything is created, and never decides anything by
  # itself.
  #
  # Similar is a rule of code, as the plan of #115 proposes it (not the
  # owner's words), with an example per case in the spec:
  #
  # * every word of one name is in the other ("Dragon Ball", "Dragon Ball Z");
  # * or both names have at least MIN_LETTERS letters and digits and differ
  #   in at most MAX_DIFFERENT of them ("Sakamoto Days", "Sakamoto Day").
  #
  # No model, no score, no setting.
  module Similarity
    MIN_LETTERS = 8
    MAX_DIFFERENT = 2

    module_function

    # One franchise however it is spaced or punctuated, as the directory
    # and the references find a name (Imports::Names.title_key).
    def same?(one, other)
      key = Imports::Names.title_key(one)
      key.present? && key == Imports::Names.title_key(other)
    end

    def similar?(one, other)
      return false if same?(one, other)

      words?(one, other) || letters?(one, other)
    end

    def words?(one, other)
      first = words(one)
      second = words(other)
      first.any? && second.any? && ((first - second).empty? || (second - first).empty?)
    end

    def letters?(one, other)
      first = Imports::Names.title_key(one)
      second = Imports::Names.title_key(other)
      [ first.size, second.size ].min >= MIN_LETTERS && (first.size - second.size).abs <= MAX_DIFFERENT && distance(first, second) <= MAX_DIFFERENT
    end

    def words(name) = Imports::Names.slug(name).split("-")

    # How many letters have to be changed, added or taken away to make one
    # key the other (Levenshtein).
    def distance(first, second)
      row = (0..second.size).to_a
      first.each_char.with_index(1) do |letter, index|
        previous = row
        row = [ index ]
        second.each_char.with_index(1) do |other, position|
          row << [ previous[position] + 1, row[position - 1] + 1, previous[position - 1] + (letter == other ? 0 : 1) ].min
        end
      end
      row.last
    end
  end
end
