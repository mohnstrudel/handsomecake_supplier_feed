require "rails_helper"

# When two names of studios may be one studio, spelled differently (#159).
RSpec.describe Shopify::StudioNames do
  word = "only a word like \"Studio\" is different"
  brackets = "the names are the same without what stands in brackets"
  letter = "one letter is different"
  shared = "both name the same studio in a collaboration"

  # Invented names of the shapes the supplier's and the shop's have.
  {
    [ "JacksHat", "JacksHat Studio" ] => word,
    [ "Jacks-Hat Toys", "JACKSHAT Studios" ] => word,
    [ "Badger Studio", "Badger (BGX) Studio" ] => brackets,
    [ "Badger [CN] Studio", "Badger（BGX）Studio" ] => brackets,
    # Two neighbours swapped, also at the end; one letter other, less, at the start and at the end.
    [ "Real Wrold Studio", "Real World Studio" ] => letter,
    [ "Marbel Studio", "Marble Studio" ] => letter,
    [ "BanLia", "BonLia" ] => letter,
    [ "Aurra Studio", "Aurora Studio" ] => letter,
    [ "Aurora Studio", "Auroras Studio" ] => letter,
    [ "Aurora Studio", "Urora Studio" ] => letter,
    [ "Badgre (BGX) Studio", "Badger Studio" ] => letter,
    # Five letters are compared by the letter, four are not.
    [ "Coral", "Coral9" ] => letter,
    [ "Cora", "Coral" ] => nil,
    [ "Alpha Studios & True Works", "Alpha Studios x TWS" ] => shared,
    [ "True Works × Alpha Studio", "Alpha Studios ft. Orbit" ] => shared,
    # Two studios.
    [ "HB Studio", "HC Studio" ] => nil,
    [ "Cop", "Cosh" ] => nil,
    [ "Dream Studio", "Discovery Dream Studio" ] => nil,
    [ "Black Studio", "BlackCat Studio" ] => nil,
    [ "Aurora Studio", "Aurroar Studio" ] => nil,
    [ "Marble Studio", "Mrabel Studio" ] => nil,
    # A studio alone, and its collaboration with another: the shop has both.
    [ "Alpha Studio", "Alpha Studios x TWS" ] => nil,
    [ "Alpha Studios x TWS", "Omega Studio & Orbit" ] => nil,
    # Nothing but brackets and a studio word says no name.
    [ "(BGX) Studio", "(CNX) Studio" ] => nil,
    [ "", "Badger Studio" ] => nil,
    [ "", "" ] => nil,
    # Without a Latin letter the name is its own key.
    [ "龍工作室", "虎工作室" ] => nil
  }.each do |(one, other), expected|
    it "says #{expected ? "\"#{expected}\"" : 'nothing'} of \"#{one}\" and \"#{other}\", either way round" do
      expect(described_class.alike(one, other)).to eq(expected)
      expect(described_class.alike(other, one)).to eq(expected)
    end
  end

  it "compares a name read before as the name itself" do
    read = described_class.read("BonLia")

    expect(described_class.read(read)).to equal(read)
    expect(described_class.alike("BanLia", read)).to eq(letter)
    expect(read).to be_frozen.and have_attributes(key: be_frozen, keys: be_frozen, parts: be_frozen)
  end
end
