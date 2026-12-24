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
  #
  # A name is compared as what it was read into once (Similarity.read):
  # the page compares every franchise without an entry with every entry of
  # the shop, and reads each name once for that.
  module Similarity
    MIN_LETTERS = 8
    MAX_DIFFERENT = 2

    # key: the name's letters and digits (Imports::Names.title_key).
    # words: its words (Imports::Names.slug).
    Name = Data.define(:key, :words)

    module_function

    def read(name)
      return name if name.is_a?(Name)

      Name.new(key: Imports::Names.title_key(name).to_s, words: Imports::Names.slug(name).split("-"))
    end

    # One franchise however it is spaced or punctuated, as the directory
    # and the references find a name (Imports::Names.title_key).
    def same?(one, other)
      key = read(one).key
      key.present? && key == read(other).key
    end

    def similar?(one, other)
      one = read(one)
      other = read(other)
      return false if same?(one, other)

      words?(one, other) || letters?(one, other)
    end

    def words?(one, other)
      first = read(one).words
      second = read(other).words
      first.any? && second.any? && ((first - second).empty? || (second - first).empty?)
    end

    def letters?(one, other)
      first = read(one).key
      second = read(other).key
      [ first.size, second.size ].min >= MIN_LETTERS && (first.size - second.size).abs <= MAX_DIFFERENT && within?(first, second, MAX_DIFFERENT)
    end

    # Whether at most `limit` letters have to be changed, added or taken
    # away to make one key the other (Levenshtein). Only the cells that can
    # still be within the limit are counted, and a row that is past it ends
    # the count: most pairs of names are told apart after a few letters.
    def within?(first, second, limit)
      return false if (first.size - second.size).abs > limit

      past = limit + 1
      row = (0..second.size).map { |position| [ position, past ].min }
      first.each_char.with_index(1) do |letter, index|
        previous = row
        row = Array.new(second.size + 1, past)
        row[0] = [ index, past ].min
        ([ index - limit, 1 ].max..[ index + limit, second.size ].min).each do |position|
          row[position] = [ previous[position] + 1, row[position - 1] + 1, previous[position - 1] + (letter == second[position - 1] ? 0 : 1), past ].min
        end
        return false if row.min >= past
      end
      row.last <= limit
    end
  end
end
