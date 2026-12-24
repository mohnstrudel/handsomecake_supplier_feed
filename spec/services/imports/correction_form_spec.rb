require "rails_helper"

RSpec.describe Imports::CorrectionForm do
  let(:franchise) { create(:franchise, name: "Elden Ring") }
  let(:prepared) do
    create(
      :prepared_product, franchise: franchise, character: "Messmer", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio",
      release_date: Date.new(2027, 9, 30), release_date_basis: "supplier_date", edition_size: 288,
      dimensions: { "height" => 68, "width" => 59.5, "depth" => 42, "unit" => "cm", "raw" => "H68 W59.5 D42CM" },
      copy: { "heading" => "Messmer", "paragraph" => "A statue.", "features" => [ "LED flame" ] },
      translations: { "de" => { "heading" => "Messmer", "paragraph" => "Eine Statue.", "features" => [ "LED-Flamme" ] } }
    )
  end
  let(:variant) { create(:prepared_variant, prepared_product: prepared, name: "Regular", scale: "1:6", sku: "DRA-MESS-REG", price_eur: BigDecimal("549")) }

  def product_form(input) = described_class.for_product(prepared, input)
  def variant_form(input) = described_class.for_variant(variant, input)

  it "yields only what differs from the present values" do
    form = product_form(
      "title" => " #{prepared.title} ", "character" => "Messmer  the Impaler", "franchise_id" => franchise.id.to_s, "release_date" => "2027-09-30",
      "edition_size" => "288", "dimensions" => { "height" => "68", "width" => "59,5", "depth" => "42.0" },
      "copy" => { "heading" => "Messmer", "paragraph" => "A statue.", "features" => "LED flame\n" },
      "translations" => { "de" => { "heading" => "Messmer", "paragraph" => "Eine Statue.", "features" => "LED-Flamme" }, "fr" => { "heading" => "", "paragraph" => " ", "features" => "" } }
    )

    expect(form).to be_valid
    expect(form.attributes).to eq("character" => "Messmer the Impaler")
  end

  it "looks only at fields that were submitted" do
    expect(product_form({}).attributes).to eq({})
    expect(product_form("theme" => "").attributes).to eq({})
    expect(product_form("character" => "").attributes).to eq("character" => nil)
  end

  it "reads measurements in centimetres and drops the supplier's wording with them" do
    expect(product_form("dimensions" => { "height" => "70", "width" => "59.5", "depth" => "" }).attributes)
      .to eq("dimensions" => { "height" => 70, "width" => 59.5, "unit" => "cm" })
    expect(product_form("dimensions" => { "height" => "", "width" => "", "depth" => "" }).attributes).to eq("dimensions" => nil)
    expect(product_form("packed_size" => { "height" => "80", "width" => "70", "depth" => "50" }).attributes)
      .to eq("packed_size" => { "height" => 80, "width" => 70, "depth" => 50, "unit" => "cm" })
    expect(product_form("packed_size" => { "height" => "", "width" => "", "depth" => "" }).attributes).to eq({})
    expect(product_form("dimensions" => { "height" => "68cm" }).errors).to eq([ "Dimensions: centimetres as numbers, such as 42 or 42.5." ])
  end

  it "gives a date a person set its own basis" do
    expect(product_form("release_date" => "2028-01-31").attributes).to eq("release_date" => Date.new(2028, 1, 31), "release_date_basis" => "manual")
    expect(product_form("release_date" => "").attributes).to eq("release_date" => nil, "release_date_basis" => nil)
    expect(product_form("release_date" => "31.01.2028").errors).to eq([ "Release date: not a date (YYYY-MM-DD)." ])
  end

  it "keeps the translations of languages the form does not carry" do
    form = product_form("translations" => { "fr" => { "heading" => "Messmer", "paragraph" => "Une statue.", "features" => "Flamme LED" }, "xx" => { "heading" => "?" } })

    expect(form.attributes["translations"].keys).to eq(%w[de fr])
    expect(product_form("translations" => { "de" => { "heading" => "", "paragraph" => "", "features" => "" } }).attributes).to eq("translations" => nil)
  end

  it "takes a description apart: one paragraph, one feature per line" do
    form = product_form("copy" => { "heading" => " New ", "paragraph" => "One.\r\n\r\nTwo.", "features" => " A \r\n\r\nB" })

    expect(form.attributes).to eq("copy" => { "heading" => "New", "paragraph" => "One. Two.", "features" => %w[A B] })
    expect(product_form("copy" => { "heading" => "", "paragraph" => "", "features" => "" }).attributes).to eq("copy" => nil)
  end

  it "accepts only a franchise the directory has" do
    other = create(:franchise, name: "Bloodborne")

    expect(product_form("franchise_id" => other.id.to_s).attributes).to eq("franchise_id" => other.id)
    expect(product_form("franchise_id" => "").attributes).to eq("franchise_id" => nil)
    expect(product_form("franchise_id" => "1 OR 1=1").errors).to eq([ "Franchise: not one of the shop's franchises." ])
    expect(product_form("franchise_id" => "0").attributes).to eq({})
  end

  describe "a variant" do
    it "reads a price as an exact amount" do
      expect(variant_form("price_eur" => "559").attributes).to eq("price_eur" => BigDecimal("559"))
      expect(variant_form("price_eur" => "559,90").attributes["price_eur"]).to eq(BigDecimal("559.9")).and be_a(BigDecimal)
      expect(variant_form("price_eur" => "549.00").attributes).to eq({})
      expect(variant_form("price_eur" => "").attributes).to eq("price_eur" => nil)
      %w[-5 1e3 5.999 549€ 1.000,00].each { |text| expect(variant_form("price_eur" => text).errors).to eq([ "Price: an amount in EUR such as 549 or 549.00." ]), text }
    end

    it "reads a scale as 1:N, and an empty field as no scale" do
      expect(variant_form("scale" => "1/4").attributes).to eq("scale" => "1:4")
      expect(variant_form("scale" => "").attributes).to eq("scale" => nil)
      expect(variant_form("scale" => "1:6").attributes).to eq({})
      expect(variant_form("scale" => "quarter").errors).to eq([ "Scale: write it as 1:4." ])
    end

    it "takes name, edition, colour and SKU as text" do
      expect(variant_form("name" => "Regular", "edition" => " Deluxe ", "color" => "", "sku" => "DRA-MESS-DLX").attributes).to eq("edition" => "Deluxe", "sku" => "DRA-MESS-DLX")
    end

    it "reads a shipping cost as an exact amount, spelt as a price is" do
      %w[549 549.00 549,00].each do |text|
        expect(variant_form("manual_shipping_cost_eur" => text).attributes["manual_shipping_cost_eur"]).to eq(BigDecimal("549")).and be_a(BigDecimal)
      end
      expect(variant_form("manual_shipping_cost_eur" => "0").attributes).to eq("manual_shipping_cost_eur" => BigDecimal("0"))
      expect(variant_form("manual_shipping_cost_eur" => "250,5").attributes).to eq("manual_shipping_cost_eur" => BigDecimal("250.5"))
    end

    it "refuses a negative shipping cost or text, and changes nothing" do
      %w[-5 -0.01 abc 1e3 5.999 250€].each do |text|
        form = variant_form("manual_shipping_cost_eur" => text)
        expect(form.errors).to eq([ "Shipping cost: an amount in EUR, 0 or more, such as 250 or 250.00." ]), text
        expect(form.attributes).to eq({}), text
      end
    end

    it "does not make an empty shipping field a shipping of 0" do
      expect(variant_form("manual_shipping_cost_eur" => "").attributes).to eq({})
      expect(variant_form("manual_shipping_cost_eur" => "  ").attributes).to eq({})

      variant.correct(manual_shipping_cost_eur: BigDecimal("400"))
      expect(variant_form("manual_shipping_cost_eur" => "").attributes).to eq("manual_shipping_cost_eur" => nil)
      expect(variant_form("manual_shipping_cost_eur" => "400.00").attributes).to eq({})
    end

    it "names the shipping cost as a person reads it" do
      expect(described_class.name_of("manual_shipping_cost_eur")).to eq("shipping cost")
      expect(described_class.name_of("price_eur")).to eq("price eur")
    end
  end

  # The owner, 2026-12-14 (#73): the fields are the shop's lists, and another value is refused.
  describe "edition, colour and scale of a variant, where the shop's entries were read" do
    before do
      store_shop_values(editions: [ "Regular", "Deluxe", "Ex" ], colours: [ "Pink", "Dark red" ], scales: [ "1:4", "1:6", "POP", "S plus" ])
      variant.update!(edition: "Regular", color: nil)
    end

    it "takes an entry of the shop under its own name" do
      expect(variant_form("edition" => "deluxe", "color" => "dark-red").attributes).to eq("edition" => "Deluxe", "color" => "Dark red")
      expect(variant_form("scale" => "s plus").attributes).to eq("scale" => "S plus")
      expect(variant_form("scale" => "1/4").attributes).to eq("scale" => "1:4")
      expect(variant_form("edition" => "", "color" => "").attributes).to eq("edition" => nil)
    end

    it "refuses a value that is not one of the shop's entries, with what to do instead" do
      form = variant_form("edition" => "Maid", "color" => "Beige", "scale" => "1:7")

      expect(form).not_to be_valid
      expect(form.errors).to eq([
        "Edition: \"Maid\" is not one of the shop's editions. Choose one from the list, or create it in Shopify and read the shop's entries again.",
        "Colour: \"Beige\" is not one of the shop's colours. Choose one from the list, or create it in Shopify and read the shop's entries again.",
        "Scale: \"1:7\" is not one of the shop's scales. Choose one from the list, or create it in Shopify and read the shop's entries again."
      ])
      expect(form.attributes).to eq({})
    end

    # The owner, 2026-12-14: the shop's "Ex" is never offered; "Ex" is Exclusive, which this shop lacks.
    it "refuses the shop's edition Ex" do
      expect(variant_form("edition" => "Ex").errors).to eq([
        "Edition: \"Ex\" is not one of the shop's editions. Choose one from the list, or create it in Shopify and read the shop's entries again."
      ])
    end

    it "does not check a value that was not changed, so that another field can be saved" do
      variant.update!(edition: "Maid")

      form = variant_form("edition" => "Maid", "sku" => "DRA-MESS-MAID")
      expect(form).to be_valid
      expect(form.attributes).to eq("sku" => "DRA-MESS-MAID")
    end

    it "refuses nothing for it without a reading" do
      form = described_class.for_variant(variant, { "edition" => "Maid" }, Imports::ShopValues.new(Shopify::References.new([])))

      expect(form.attributes).to eq("edition" => "Maid")
    end
  end

  describe "the lines that say what a variant's letter stands for (#117)" do
    before do
      %w[A B Combo].each { |edition| create(:prepared_variant, prepared_product: prepared, edition: edition) }
      prepared.version_lines.create!(label: "A", text: "Tokomaki")
      prepared.reload
    end

    def lines_form(input, options = {}) = described_class.for_version_lines(prepared, input, **options)

    it "yields the texts that differ, squished, and nil for a line that is emptied" do
      form = lines_form("A" => " Tokomaki ", "B" => "Sufolaki  the\nyounger", "Combo" => " ")

      expect(form).to be_valid
      expect(form.attributes).to eq("B" => "Sufolaki the younger")
      expect(lines_form("A" => "").attributes).to eq("A" => nil)
    end

    it "refuses a line of more than 80 characters and never cuts it" do
      form = lines_form("A" => "T" * 81, "B" => "S" * 80)

      expect(form.errors).to eq([ "Line A: at most 80 characters (it has 81)." ])
      expect(form.attributes).to eq("B" => "S" * 80)
    end

    it "reads only the labels a variant holds, and only what was submitted" do
      form = lines_form("C" => "Mirokami", "Exclusive" => "Extra bust", "B" => [ "no text" ])

      expect(form).to be_valid
      expect(form.attributes).to be_empty
      expect(lines_form({}).attributes).to be_empty
    end

    # A tab that is older than a run: the preparation changed a line since
    # the page showed it. Saving another field must not lock that one.
    it "leaves a field alone that is as the page showed it, whatever the row holds by now" do
      prepared.version_lines.find_by!(label: "A").update!(text: "Tokomaki the Elder")
      prepared.reload

      stale = lines_form({ "A" => "Tokomaki", "B" => "Sufolaki" }, shown: { "A" => "Tokomaki", "B" => "" })
      typed = lines_form({ "A" => "Tokomaki!", "B" => "" }, shown: { "A" => "Tokomaki", "B" => "" })

      expect(stale.attributes).to eq("B" => "Sufolaki")
      expect(typed.attributes).to eq("A" => "Tokomaki!")
      # Without what the page showed, the row is what a field is compared with.
      expect(lines_form("A" => "Tokomaki").attributes).to eq("A" => "Tokomaki")
      # Spaces the browser sent are no change, and a field that was emptied is one.
      expect(lines_form({ "A" => " Tokomaki " }, shown: { "A" => "Tokomaki" }).attributes).to be_empty
      expect(lines_form({ "A" => "" }, shown: { "A" => "Tokomaki" }).attributes).to eq("A" => nil)
    end

    # The lines in the other languages (#117, the plan's part 3).
    describe "in the other languages" do
      before do
        prepared.version_lines.find_by!(label: "A").update!(translations: { "de" => { "text" => "Der Tokomaki", "of" => "Tokomaki" }, "fr" => { "text" => "Le Tokomaki", "of" => "another line" } })
        prepared.reload
      end

      # As the page posts them: with the English lines beside them.
      def changed(translations, english: { "A" => "Tokomaki", "B" => "", "Combo" => "A and B" }, **options) = lines_form(english, translations: translations, shown: { "A" => "Tokomaki", "B" => "", "Combo" => "A and B" }, **options)

      it "yields the texts that differ, by language, squished, and nil for one that is emptied" do
        expect(changed({ "de" => { "A" => " Der  Tokomaki ", "B" => "" }, "fr" => { "A" => "" } }).translations).to be_empty
        expect(changed({ "de" => { "A" => "", "B" => " Der  Junge " }, "fr" => { "A" => "Le Tokomaki" } }).translations).to eq("de" => { "A" => nil, "B" => "Der Junge" }, "fr" => { "A" => "Le Tokomaki" })
      end

      it "leaves a field alone that is as the page showed it, and takes only texts of a label a variant holds in a language of the shop" do
        expect(changed({ "de" => { "A" => "Der Alte" } }, translations_shown: { "de" => { "A" => "Der Alte" } }).translations).to be_empty
        expect(changed({ "de" => { "Z" => "x" }, "it" => { "A" => "x" }, "fr" => "text" }).translations).to be_empty
      end

      # A tab older than a run, or than another tab's save (review of 2026-12-24).
      describe "beside an English line that is another by now" do
        let(:typed) { { "de" => { "A" => "Der Junge" }, "fr" => { "A" => "" } } }

        before do
          prepared.version_lines.find_by!(label: "A").update!(text: "Tokomaki the Elder", translations: { "fr" => { "text" => "Tokomaki l'aîné", "of" => "Tokomaki the Elder" } })
          prepared.reload
        end

        it "refuses the field, an emptied one too, and keeps what was typed; the other fields are taken" do
          form = changed(typed.deep_merge("de" => { "B" => "Der Sufolaki" }), english: { "A" => "Tokomaki", "B" => "Sufolaki", "Combo" => "A and B" })

          expect(form).to be_valid
          expect(form.refused).to eq("de" => { "A" => "Der Junge" }, "fr" => { "A" => nil })
          expect(form.translations).to eq("de" => { "B" => "Der Sufolaki" })
          expect(form.attributes).to eq("B" => "Sufolaki")
          expect(form.translated_lines).to eq("B" => "Sufolaki")
        end

        it "takes it for the English line typed with it, and refuses it where the form has none" do
          form = changed(typed, english: { "A" => " The  elder " })
          expect(form).to have_attributes(refused: {}, attributes: { "A" => "The elder" }, translations: { "de" => { "A" => "Der Junge" }, "fr" => { "A" => nil } }, translated_lines: { "A" => "The elder" })

          expect(changed(typed, english: {})).to have_attributes(refused: { "de" => { "A" => "Der Junge" }, "fr" => { "A" => nil } }, translations: {})
        end

        it "refuses “Still right” too" do
          row = prepared.version_lines.find_by!(label: "A")
          row.correct("translation_de" => { "text" => "Der Alte", "of" => "The elder" })
          row.save!
          prepared.reload
          same = { "de" => { "A" => "Der Alte" } }

          expect(changed(same, translations_shown: same, keep: %w[A/de])).to have_attributes(refused: same, translations: {})
          expect(changed(same, translations_shown: same, keep: %w[A/de], english: { "A" => "Tokomaki the Elder" })).to have_attributes(refused: {}, translations: same)
        end
      end

      it "refuses one of more than 80 characters" do
        form = changed({ "de" => { "A" => "T" * 81 }, "fr" => { "A" => "T" * 80 } })

        expect(form).not_to be_valid
        expect(form.errors).to eq([ "Line A (German): at most 80 characters (it has 81)." ])
      end

      it "confirms a person's text whose English line changed only where the form says so" do
        row = prepared.version_lines.find_by!(label: "A")
        row.correct("translation_de" => { "text" => "Der Alte", "of" => "The elder" })
        row.save!
        prepared.reload
        same = { "de" => { "A" => "Der Alte" } }

        expect(changed(same).translations).to be_empty
        expect(changed(same, translations_shown: same).translations).to be_empty
        expect(changed(same, translations_shown: same, keep: %w[A A/fr]).translations).to be_empty
        expect(changed(same, translations_shown: same, keep: %w[A/de]).translations).to eq(same)
        # One that is of the present line is not touched by the mark.
        row.update!(translations: { "de" => { "text" => "Der Alte", "of" => "Tokomaki" } })
        prepared.reload
        expect(changed(same, translations_shown: same, keep: %w[A/de]).translations).to be_empty
      end
    end

    it "confirms a person's line whose letter moved only where the form says so" do
      mine = prepared.version_lines.find_by!(label: "A")
      mine.correct("text" => "The elder sister")
      mine.update!(details: { "held_by" => %w[gone] })
      prepared.reload
      same = { "A" => "The elder sister" }

      expect(lines_form(same, shown: same).attributes).to be_empty
      expect(lines_form(same, shown: same, keep: %w[B]).attributes).to be_empty
      expect(lines_form(same, shown: same, keep: %w[A]).attributes).to eq(same)
      expect(lines_form(same, shown: same, keep: "A").attributes).to eq(same)
      # A line that is not outdated is not touched by the mark.
      mine.update!(details: { "held_by" => Imports::VersionLines.holders(prepared.active_variants.to_a, "A") })
      prepared.reload
      expect(lines_form(same, shown: same, keep: %w[A]).attributes).to be_empty
    end
  end
end
