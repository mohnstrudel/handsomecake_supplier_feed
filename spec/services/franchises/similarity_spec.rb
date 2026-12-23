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

  it "counts the letters that differ" do
    expect(described_class.distance("sakamotodays", "sakamotoday")).to eq(1)
    expect(described_class.distance("kitten", "sitting")).to eq(3)
    expect(described_class.distance("", "abc")).to eq(3)
    expect(described_class.distance("abc", "abc")).to eq(0)
  end
end
