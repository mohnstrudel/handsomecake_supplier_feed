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
    # The word "Studio" misspelt: swapped, one less, other, more; also with a word behind it, brackets, and beside no word at all.
    [ "Wonder Moon Stuido", "Wonder Moon Studio" ] => word,
    [ "Wonder Moon Stuido", "Wonder Moon" ] => word,
    [ "Wonder Moon Studo", "Wonder Moon Studios" ] => word,
    [ "Ace Stduio", "Ace Studio" ] => word,
    [ "Ace Stduio", "Ace" ] => word,
    [ "Ace Studia", "Ace Studio" ] => word,
    [ "Ace Studioo", "Ace Studio" ] => word,
    [ "Ace Sstudio", "Ace Studio" ] => word,
    [ "Ace Stuido Toys", "Ace Studio" ] => word,
    [ "Ace Stuido", "Ace (BGX) Studio" ] => brackets,
    [ "Ace (BGX) Stuido", "Ace Studio" ] => brackets,
    [ "Ace Stuido (BGX)", "Ace" ] => brackets,
    # Glued to the name.
    [ "WonderMoonStudio", "Wonder Moon" ] => word,
    [ "WonderMoonStudios", "Wonder Moon Studio" ] => word,
    [ "Wonder MoonStudio", "Wonder Moon Studio" ] => word,
    [ "HBStudio", "HB Studio" ] => word,
    [ "HStudio", "H Studio" ] => word,
    [ "WonderMoonStudio (BGX)", "Wonder Moon" ] => brackets,
    [ "WonderMonStudio", "Wonder Moon Studio" ] => letter,
    # In a collaboration.
    [ "Alpha Stuido & True Works", "Alpha Studios x TWS" ] => shared,
    [ "AlphaStudio x TWS", "Alpha & Orbit" ] => shared,
    # The word alone is judged, never the name with it: short names stay two studios.
    [ "HB Stuido", "HC Studio" ] => nil,
    [ "HBStudio", "HCStudio" ] => nil,
    [ "Ace Stuido", "Ade Studio" ] => nil,
    [ "Alpha x Stuido", "Omega x Stuido" ] => nil,
    # A name of nothing but such words is a name, and in brackets' company none.
    [ "Stuido Toys", "Studio Toys" ] => letter,
    [ "Stuido", "Wonder Moon Studio" ] => nil,
    [ "ToyStudio", "Wonder Moon Studio" ] => nil,
    [ "(BGX) Stuido", "(CNX) Stuido" ] => nil,
    # Two neighbours swapped, also at the end; one letter other, less, at the start and at the end.
    [ "Grand Wrold Studio", "Grand World Studio" ] => letter,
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

  it "keeps the key of a name made of such a word alone" do
    { "Studio" => "studio", "Stuido" => "stuido", "Studios" => "studios", "ToyStudio" => "toystudio", "Toy Studios" => "toystudios", "Wonder Moon Stuido" => "wondermoon" }.each do |name, key|
      expect(described_class.read(name).key).to eq(key), name
    end
  end

  it "compares a name read before as the name itself" do
    read = described_class.read("BonLia")

    expect(described_class.read(read)).to equal(read)
    expect(described_class.alike("BanLia", read)).to eq(letter)
    expect(read).to be_frozen.and have_attributes(key: be_frozen, keys: be_frozen, parts: be_frozen)
  end
end
