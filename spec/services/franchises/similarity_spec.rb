require "rails_helper"

# Whether two names are one franchise, or only alike (#115): an example per
# case of the rule.
RSpec.describe Franchises::Similarity do
  it "takes two names for the same franchise however they are spaced, cased or punctuated, as the directory does" do
    [ [ "Re:Zero", "re zero" ], [ "Sakamoto Days", "SAKAMOTO-DAYS" ], [ "Jujutsu Kaisen", "JujutsuKaisen" ] ].each do |one, other|
      expect(described_class.same?(one, other)).to be(true), "#{one} / #{other}"
      expect(described_class.similar?(one, other)).to be(false)
    end
    expect(described_class.same?("", "")).to be(false)
    expect(described_class.same?(nil, "Re:Zero")).to be(false)
  end

  it "calls two names similar where every word of one is in the other" do
    [ [ "Dragon Ball", "Dragon Ball Z" ], [ "Zelda", "The Legend of Zelda" ], [ "Sakamoto", "Sakamoto Days" ], [ "Ball Dragon Z", "Dragon Ball" ] ].each do |one, other|
      expect(described_class.similar?(one, other)).to be(true), "#{one} / #{other}"
      expect(described_class.similar?(other, one)).to be(true)
    end
  end

  it "calls two names of at least 8 letters similar where at most 2 letters differ" do
    [ [ "Sakamoto Days", "Sakamoto Day" ], [ "Sakamoto Days", "Sakamato Dayz" ], [ "Jujutsu Kaisen", "Jujitsu Kaisen" ], [ "Chainsaw Man", "Chainsawman 2" ] ].each do |one, other|
      expect(described_class.similar?(one, other)).to be(true), "#{one} / #{other}"
      expect(described_class.similar?(other, one)).to be(true)
    end
  end

  it "calls nothing else similar: other words, three letters apart, or a short name a letter apart" do
    [ [ "One Piece", "One Punch Man" ], [ "Sakamoto Days", "Sakamoto Dance" ], [ "Bleach", "Blench" ], [ "Naruto", "Boruto" ], [ "Dragon Ball", "Dragon Quest" ],
      [ "Elden Ring", "Sakamoto Days" ] ].each do |one, other|
      expect(described_class.similar?(one, other)).to be(false), "#{one} / #{other}"
    end
    expect(described_class.similar?("", "Dragon Ball")).to be(false)
    expect(described_class.similar?(nil, nil)).to be(false)
  end

  # The boundary of the rule's two numbers: 8 letters, and 2 of them.
  it "needs 8 letters in both names before letters count: 8 are enough, 7 in either are not" do
    expect(described_class.similar?("Overlord", "Overlard")).to be(true)
    expect(described_class.similar?("Overlord", "Overlor")).to be(false)
    expect(described_class.similar?("Berserk", "Berzerk")).to be(false)
    expect(described_class::MIN_LETTERS).to eq(8)
    expect(described_class::MAX_DIFFERENT).to eq(2)
  end

  it "says whether at most so many letters differ, as counting all of them would" do
    count = lambda do |first, second|
      row = (0..second.size).to_a
      first.each_char.with_index(1) do |letter, index|
        previous = row
        row = [ index ]
        second.each_char.with_index(1) { |other, position| row << [ previous[position] + 1, row[position - 1] + 1, previous[position - 1] + (letter == other ? 0 : 1) ].min }
      end
      row.last
    end
    words = %w[sakamotodays sakamotoday sakamatodayz sakamotodance kitten sitting abc abd xbcd dragonball dragonballz ballz] + [ "" ]

    words.product(words, [ 0, 1, 2, 3 ]).each do |first, second, limit|
      expect(described_class.within?(first, second, limit)).to be(count.call(first, second) <= limit), "#{first} / #{second} within #{limit}"
    end
    expect(count.call("kitten", "sitting")).to eq(3)
  end

  it "reads a name once and compares what it read: the page compares every franchise with every entry of the shop" do
    read = described_class.read("Sakamoto Days")

    expect(read).to have_attributes(key: Imports::Names.title_key("Sakamoto Days"), words: %w[sakamoto days])
    expect(described_class.read(read)).to equal(read)
    expect(described_class.similar?(read, described_class.read("Sakamoto Day"))).to be(true)
    expect(described_class.same?(read, "SAKAMOTO-DAYS")).to be(true)
    expect(described_class.read(nil)).to have_attributes(key: "", words: [])
  end
end
