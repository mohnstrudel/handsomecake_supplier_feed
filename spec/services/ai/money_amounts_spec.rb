require "rails_helper"

# A money amount in a description is found by code (docs/IMPORT.md,
# copy_money_amount): the prompt's rule against prices can be edited.
RSpec.describe Ai::MoneyAmounts do
  describe ".find" do
    it "finds a currency sign or code before or after a number, with the separators of a price" do
      {
        "Only $599 for this statue." => [ "$599" ], "US$ 1,299.00 at most" => [ "US$ 1,299.00" ], "HK$1,280" => [ "HK$1,280" ],
        "NT$ 3,990" => [ "NT$ 3,990" ], "priced at 599 USD" => [ "599 USD" ], "USD 599" => [ "USD 599" ], "USD599" => [ "USD599" ],
        "49,90 €" => [ "49,90 €" ], "€49" => [ "€49" ], "1.299,00 €" => [ "1.299,00 €" ], "£30" => [ "£30" ], "¥89,800" => [ "¥89,800" ],
        "＄500" => [ "＄500" ], "₩150,000" => [ "₩150,000" ], "RMB 1299" => [ "RMB 1299" ], "599$" => [ "599$" ], "100 CHF" => [ "100 CHF" ],
        "99¢" => [ "99¢" ], "EUR 649" => [ "EUR 649" ], "From $49 to $99." => [ "$49", "$99" ]
      }.each { |text, amounts| expect(described_class.find(text)).to eq(amounts), text }
    end

    it "lets a number without a currency through: scales, versions, years, counts, sizes" do
      [
        "A 1/4 scale statue", "1:6 Resin Statue", "Reze 2.0", "Version 2.0 of the sculpt", "It arrives in 2026.", "Born in 1999",
        "24K gold leaf", "100% hand-painted", "Three heads and 2 pairs of hands", "Limited to 500 pieces", "No. 1 of 500", "#12",
        "45 cm tall", "1/4 and 1/6 versions, 2.0 edition", "Figure 3-in-1"
      ].each { |text| expect(described_class.find(text)).to eq([]), text }
    end

    it "lets a sign or code through that stands beside no number, and words that only begin like a code" do
      [ "Ke$ha in her stage outfit", "a $ sign on the base", "$-shaped pendant", "EURO 2024 edition", "AUDIO 5", "XUSD 5", "USDA 5", "the € symbol" ]
        .each { |text| expect(described_class.find(text)).to eq([]), text }
    end

    it "does not look for amounts in words, codes in small letters, or CNY, which is Chinese New Year as well" do
      expect(described_class.find("fifty dollars")).to eq([])
      expect(described_class.find("usd 599")).to eq([])
      expect(described_class.find("The CNY 2025 edition")).to eq([])
    end
  end

  describe ".in_copy" do
    it "says where each amount stands, in the order of the description" do
      copy = { "heading" => "Only $599", "paragraph" => "A 1/4 statue for 599 USD.", "features" => [ "LED", "Base 2.0", "Costs €49" ] }

      expect(described_class.in_copy(copy)).to eq([ [ "the heading", "$599" ], [ "the paragraph", "599 USD" ], [ "feature 3", "€49" ] ])
    end

    it "finds nothing in a description without an amount, or without a text" do
      expect(described_class.in_copy({ "heading" => "Reze 2.0", "paragraph" => "A 1/6 statue from 2026.", "features" => [ "Limited to 300 pieces" ] })).to eq([])
      expect(described_class.in_copy(nil)).to eq([])
    end
  end
end
