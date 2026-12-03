require "rails_helper"

RSpec.describe Normalization::Dimensions do
  describe ".parse" do
    context "with axis labels" do
      it "parses the supplier's compact form with one trailing unit" do
        expect(described_class.parse("H68 W59 D42CM")).to eq(
          "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "raw" => "H68 W59 D42CM"
        )
      end

      it "parses a single labelled value and keeps the fraction" do
        expect(described_class.parse("H27.5CM")).to eq("height" => 27.5, "unit" => "cm", "raw" => "H27.5CM")
      end

      it "returns whole numbers as integers and fractions as floats" do
        result = described_class.parse("H68 W27.5CM")

        expect(result["height"]).to be_a(Integer).and eq(68)
        expect(result["width"]).to be_a(Float).and eq(27.5)
      end

      it "understands spelled-out labels with separators" do
        expect(described_class.parse("Height: 45cm")).to include("height" => 45, "unit" => "cm")
        expect(described_class.parse("H:68cm/W:59cm/D:42cm")).to include("height" => 68, "width" => 59, "depth" => 42, "unit" => "cm")
      end

      it "understands labels that follow the value" do
        expect(described_class.parse("68cm (H) x 59cm (W) x 42cm (D)")).to include("height" => 68, "width" => 59, "depth" => 42, "unit" => "cm")
        expect(described_class.parse("45cm tall, 30cm wide, 25cm deep")).to include("height" => 45, "width" => 30, "depth" => 25, "unit" => "cm")
      end

      it "supports a length axis" do
        expect(described_class.parse("L30 W20 H10 cm")).to eq(
          "height" => 10, "width" => 20, "length" => 30, "unit" => "cm", "raw" => "L30 W20 H10 cm"
        )
      end

      it "accepts a decimal comma" do
        expect(described_class.parse("H68,5 W59 D42CM")).to include("height" => 68.5, "width" => 59, "depth" => 42)
      end

      it "matches full-width characters while preserving the original text as raw" do
        expect(described_class.parse("Ｈ６８ Ｗ５９ Ｄ４２ＣＭ")).to eq(
          "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "raw" => "Ｈ６８ Ｗ５９ Ｄ４２ＣＭ"
        )
      end

      it "collapses whitespace (including non-breaking spaces) in raw" do
        expect(described_class.parse("  H68   W59 D42CM ")).to include("height" => 68, "raw" => "H68 W59 D42CM")
      end

      it "ignores surrounding text" do
        expect(described_class.parse("Size: H68 W59 D42CM")).to include("height" => 68, "width" => 59, "depth" => 42, "unit" => "cm")
      end
    end

    context "without axis labels" do
      it "returns the values in their original order under \"unlabeled\"" do
        expect(described_class.parse("68 x 59 x 42 cm")).to eq("unlabeled" => [ 68, 59, 42 ], "unit" => "cm", "raw" => "68 x 59 x 42 cm")
      end

      it "accepts the multiplication sign and the asterisk as separators" do
        expect(described_class.parse("68 × 59 × 42 cm")).to include("unlabeled" => [ 68, 59, 42 ], "unit" => "cm")
        expect(described_class.parse("68*59*42cm")).to include("unlabeled" => [ 68, 59, 42 ], "unit" => "cm")
      end

      it "accepts two values" do
        expect(described_class.parse("68 x 59 cm")).to include("unlabeled" => [ 68, 59 ], "unit" => "cm")
      end

      it "does not assign axes it cannot know" do
        expect(described_class.parse("68 x 59 x 42 cm").keys).to contain_exactly("unlabeled", "unit", "raw")
      end

      it "returns nil for a single value because its axis is unknown" do
        expect(described_class.parse("68 cm")).to be_nil
      end

      it "returns nil for more than three values" do
        expect(described_class.parse("10 x 20 x 30 x 40 cm")).to be_nil
      end
    end

    context "when converting units to centimetres" do
      it "converts millimetres" do
        expect(described_class.parse("H680 W590 D420MM")).to eq(
          "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "source_unit" => "mm", "raw" => "H680 W590 D420MM"
        )
      end

      it "converts unlabelled millimetres" do
        expect(described_class.parse("12mm x 5mm x 3mm")).to include("unlabeled" => [ 1.2, 0.5, 0.3 ], "unit" => "cm", "source_unit" => "mm")
      end

      it "converts inches and rounds to two decimals" do
        expect(described_class.parse("Height: 26.8 in, Width: 10 in")).to eq(
          "height" => 68.07, "width" => 25.4, "unit" => "cm", "source_unit" => "in", "raw" => "Height: 26.8 in, Width: 10 in"
        )
      end

      it "understands the inch mark and the spelled-out unit" do
        expect(described_class.parse("Height 26\" Width 10\"")).to include("height" => 66.04, "width" => 25.4, "source_unit" => "in")
        expect(described_class.parse("H 10 inches")).to include("height" => 25.4, "unit" => "cm", "source_unit" => "in")
      end

      it "converts metres" do
        expect(described_class.parse("1.2m x 0.5m")).to include("unlabeled" => [ 120, 50 ], "unit" => "cm", "source_unit" => "m")
      end

      it "does not add source_unit when the source is already centimetres" do
        expect(described_class.parse("H68 W59 D42 centimeters")).to eq(
          "height" => 68, "width" => 59, "depth" => 42, "unit" => "cm", "raw" => "H68 W59 D42 centimeters"
        )
      end
    end

    context "when the unit is missing or ambiguous" do
      it "returns nil for labelled values without a unit instead of guessing" do
        expect(described_class.parse("H68 W59 D42")).to be_nil
        expect(described_class.parse("H42")).to be_nil
      end

      it "returns nil for unlabelled values without a unit instead of guessing" do
        expect(described_class.parse("68x59x42")).to be_nil
        expect(described_class.parse("42 x 30")).to be_nil
        expect(described_class.parse("42")).to be_nil
      end

      it "returns nil when different units are mixed" do
        expect(described_class.parse("H68cm W10in")).to be_nil
      end
    end

    context "with unreadable input" do
      it "returns nil for nil and blank text" do
        expect(described_class.parse(nil)).to be_nil
        expect(described_class.parse("")).to be_nil
        expect(described_class.parse("   ")).to be_nil
      end

      it "returns nil for text without dimensions" do
        expect(described_class.parse("abc")).to be_nil
        expect(described_class.parse("N/A")).to be_nil
        expect(described_class.parse("approximately life size")).to be_nil
      end
    end
  end
end
