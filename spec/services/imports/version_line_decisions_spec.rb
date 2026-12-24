require "rails_helper"

# A person writes what a letter of the variants stands for (owner,
# 2026-12-23, #117; docs/IMPORT.md, "What the letters stand for"): a
# decision like any other, logged, under the product's lock, and each line
# locked alone.
RSpec.describe Imports::Decisions, "version lines" do
  let(:by) { "owner@example.com" }
  let(:prepared) { create(:prepared_product, supplier_product: create(:product, :published)) }
  let!(:variants) { [ "Regular A", "Exclusive A", "B", "Combo" ].map { |edition| create(:prepared_variant, prepared_product: prepared, edition: edition) } }
  let!(:line) { prepared.version_lines.create!(label: "A", text: "Tokomaki", source: "option", field_origins: { "text" => "supplier" }) }
  let!(:step) { prepared.steps.create!(name: "version_lines", status: "succeeded", input_fingerprint: "a" * 64) }

  def decisions = described_class.new(prepared.reload, by: by)
  def rows = prepared.version_lines.reload.to_h { |row| [ row.label, [ row.text, row.origin_of("text"), row.locked?("text") ] ] }

  it "sets the lines that differ, locks each alone and logs their labels" do
    expect(decisions.correct_version_lines("A" => "Tokomaki", "B" => "  Sufolaki \n the younger ", "Combo" => "Both of them")).to be(true)

    expect(rows).to eq("A" => [ "Tokomaki", "supplier", false ], "B" => [ "Sufolaki the younger", "manual", true ], "Combo" => [ "Both of them", "manual", true ])
    expect(prepared.decisions.sole).to have_attributes(action: "correct_version_lines", decided_by: by, details: { "labels" => %w[B Combo] })
    expect(prepared.reload.locked_fields).to be_empty
  end

  it "keeps with each line the variants its label was on, by the keys of the listing's variants" do
    decisions.correct_version_lines("A" => "The elder sister", "B" => "Sufolaki", "Combo" => "Both of them")

    expect(prepared.version_lines.reload.to_h { |row| [ row.label, row.details["held_by"] ] }).to eq(
      "A" => variants.first(2).map(&:variant_key).sort, "B" => [ variants[2].variant_key ], "Combo" => [ variants[3].variant_key ]
    )
    # What code noted of the line stays beside it.
    line.reload
    expect(line.details.keys).to eq(%w[held_by])
  end

  it "takes a line given again as it is where its label moved to other variants: the person says it still fits" do
    decisions.correct_version_lines("A" => "The elder sister")
    variants[1].update!(edition: "Exclusive B")
    expect(Imports::VersionLines.outdated?(line.reload, prepared.reload.active_variants.to_a)).to be(true)

    expect(decisions.correct_version_lines("A" => "The elder sister")).to be(true)

    expect(line.reload.details["held_by"]).to eq([ variants[0].variant_key ])
    expect(Imports::VersionLines.outdated?(line, prepared.reload.active_variants.to_a)).to be(false)
    expect(prepared.decisions.order(:id).last.details).to eq("labels" => %w[A])
    expect(decisions.correct_version_lines("A" => "The elder sister")).to be(false)
  end

  it "changes and logs nothing where every line is what it was, and makes no row for an empty text" do
    expect(decisions.correct_version_lines("A" => "Tokomaki", "B" => " ")).to be(false)

    expect(rows).to eq("A" => [ "Tokomaki", "supplier", false ])
    expect(prepared.decisions).to be_empty
  end

  it "empties a line, and the empty line is the person's" do
    decisions.correct_version_lines("A" => "")

    expect(rows).to eq("A" => [ nil, nil, true ])
    expect(prepared.reload.version_lines_for).to be_empty
  end

  it "refuses a line of more than 80 characters, whole: nothing of the form is saved" do
    expect { decisions.correct_version_lines("B" => "Sufolaki", "A" => "T" * 81) }.to raise_error(Imports::Error, "Line A: at most 80 characters (it has 81).")

    expect(rows).to eq("A" => [ "Tokomaki", "supplier", false ])
    expect(prepared.decisions).to be_empty
    expect(decisions.correct_version_lines("A" => "T" * 80)).to be(true)
  end

  it "refuses a label no active variant holds" do
    variants[2].update!(status: "withdrawn")

    expect { decisions.correct_version_lines("B" => "Sufolaki") }.to raise_error(Imports::Error, "No variant of the product holds \"B\": there is no line to write.")
    variants[1].update!(status: "withdrawn")
    expect { decisions.correct_version_lines("Exclusive" => "Extra bust") }.to raise_error(Imports::Error, /No variant of the product holds "Exclusive"/)
    expect { decisions.correct_version_lines({}, "de" => { "Exclusive" => "Extra-Büste" }) }.to raise_error(Imports::Error, /No variant of the product holds "Exclusive"/)
    expect(rows.keys).to eq(%w[A])
  end

  it "hands a line back: unlocked, its text kept until the step writes it again, logged" do
    decisions.correct_version_lines("A" => "Mine")

    expect(decisions.unlock_version_line("A")).to be(true)

    expect(rows).to eq("A" => [ "Mine", "manual", false ])
    # Also where no run came between the line and its return: the step writes it again.
    expect(step.reload.input_fingerprint).to be_nil
    expect(prepared.decisions.order(:id).last).to have_attributes(action: "unlock_version_line", details: { "label" => "A" })
  end

  it "hands back a line whose label moved without its words: unlocked, they would be sent for the other version until the step ran" do
    decisions.correct_version_lines("A" => "The elder sister")
    variants[0].update!(edition: "B")
    variants[1].update!(edition: "B")
    variants[2].update!(edition: "A")
    expect(prepared.reload.version_lines_for).to be_empty

    expect(decisions.unlock_version_line("A")).to be(true)

    expect(rows["A"]).to eq([ nil, nil, false ])
    expect(prepared.reload.version_lines_for).to be_empty
    expect(step.reload.input_fingerprint).to be_nil
  end

  it "hands nothing back where the line is not a person's, or there is none" do
    expect(decisions.unlock_version_line("A")).to be(false)
    expect(decisions.unlock_version_line("Z")).to be(false)
    expect(step.reload.input_fingerprint).to eq("a" * 64)
    expect(prepared.decisions).to be_empty
  end

  # The line in another language (#117, the plan's part 3): a field of its own, locked alone.
  describe "in another language" do
    let!(:translation) { prepared.steps.create!(name: "translation", status: "succeeded", input_fingerprint: "b" * 64, result: { "details" => { "lines" => %w[A] }, "review" => [] }) }

    def fields(label = "A") = prepared.version_lines.reload.find_by(label: label).then { |row| [ row.translations, row.field_origins, row.locked_fields ] }

    before { line.update!(translations: { "de" => { "text" => "Der Tokomaki", "of" => "Tokomaki" }, "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" } }, field_origins: { "text" => "supplier", "translation_de" => "model", "translation_fr" => "model" }) }

    it "sets the one that differs with the English line it is of, locks it alone and logs it" do
      expect(decisions.correct_version_lines({}, "de" => { "A" => " Tokomaki,  der Alte " }, "fr" => { "A" => "Le Tokomaki" })).to be(true)

      expect(fields).to eq([
        { "de" => { "text" => "Tokomaki, der Alte", "of" => "Tokomaki" }, "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" } },
        { "text" => "supplier", "translation_de" => "manual", "translation_fr" => "model" }, %w[translation_de]
      ])
      expect(prepared.decisions.sole.details).to eq("labels" => [], "translations" => [ "A (de)" ])
      expect(translation.reload.input_fingerprint).to eq("b" * 64)
      expect(decisions.correct_version_lines({}, "de" => { "A" => "Tokomaki, der Alte" })).to be(false)
    end

    it "takes the English line of the same form, and leaves the languages it does not name with the one before" do
      decisions.correct_version_lines({ "A" => "Tokomaki the Elder" }, "de" => { "A" => "Tokomaki der Alte" })

      expect(line.reload.translations).to eq("de" => { "text" => "Tokomaki der Alte", "of" => "Tokomaki the Elder" }, "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" })
      expect([ line.translation("de"), line.translation("fr") ]).to eq([ "Tokomaki der Alte", nil ])
      expect(prepared.decisions.sole.details).to eq("labels" => %w[A], "translations" => [ "A (de)" ])
    end

    it "takes a text given again where the English line is another since: the person says it still fits" do
      decisions.correct_version_lines({}, "de" => { "A" => "Der Alte" })
      decisions.correct_version_lines("A" => "The elder")
      expect(line.reload.translation_outdated?("de")).to be(true)

      expect(decisions.correct_version_lines({}, "de" => { "A" => "Der Alte" })).to be(true)
      expect(line.reload.translation_outdated?("de")).to be(false)
      expect(line.reload.translation("de")).to eq("Der Alte")
      decisions.correct_version_lines("A" => "The eldest")
      expect(decisions.correct_version_lines({}, "de" => { "A" => "" })).to be(true)
      expect(line.reload.translations).to eq("fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" })
    end

    it "is at most 80 characters long, whoever writes it" do
      expect(PreparedVersionLine.new(prepared_product: prepared, label: "B", translations: { "fr" => { "text" => "T" * 80, "of" => "x" } })).to be_valid
      expect(PreparedVersionLine.new(prepared_product: prepared, label: "B", translations: { "fr" => { "text" => "T" * 81, "of" => "x" } })).not_to be_valid
    end

    it "empties one: the English words stand there, and the empty field is the person's" do
      decisions.correct_version_lines({}, "de" => { "A" => " " })

      expect(fields).to eq([ { "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" } }, { "text" => "supplier", "translation_fr" => "model" }, %w[translation_de] ])
      expect(prepared.reload.version_lines_for("de")).to eq([ %w[A Tokomaki] ])
    end

    it "refuses one that is too long, of no English line, or in no language of the shop, and saves nothing of the form" do
      {
        { "de" => { "A" => "T" * 81 } } => "Line A (German): at most 80 characters (it has 81).",
        { "fr" => { "B" => "Sufolaki" } } => "Line B (French): there is no English line it could be the translation of. Write that first.",
        { "it" => { "A" => "Il Tokomaki" } } => "Unknown language."
      }.each do |translations, message|
        expect { decisions.correct_version_lines({ "Combo" => "Both of them" }, translations) }.to raise_error(Imports::Error, message)
      end
      expect(rows).to eq("A" => [ "Tokomaki", "supplier", false ])
      expect(decisions.correct_version_lines({}, "fr" => { "B" => "" })).to be(false)
      expect(prepared.decisions).to be_empty
    end

    # The race: the line changed between the reading of the form and the lock.
    it "refuses one written for another English line than there is, and saves nothing" do
      expect { decisions.correct_version_lines({ "Combo" => "Both of them" }, { "de" => { "A" => "Der Alte" } }, { "A" => "The elder" }) }
        .to raise_error(Imports::Error, "Line A: the English line changed meanwhile. Load the page again and check the German one.")
      expect(rows).to eq("A" => [ "Tokomaki", "supplier", false ])

      expect(decisions.correct_version_lines({ "A" => "The elder" }, { "de" => { "A" => "Der Alte" } }, { "A" => "The elder" })).to be(true)
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("Der Alte")
    end

    # What the step noted of a line is read anew with every state (Imports::State), without a run.
    it "ends the wait for a person with the last open line, in the same decision, and leaves the step's record alone" do
      translation.update!(result: { "details" => { "lines" => %w[A], "untranslated" => { "de" => [ %w[A Tokomaki] ] } }, "review" => [] })
      line.update!(translations: { "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" } })
      Imports::State.refresh!(prepared.reload)
      expect(prepared.reload.review_reasons.map { |entry| entry["code"] }).to include("translation_incomplete")

      decisions.correct_version_lines({}, { "de" => { "A" => "Der Alte" } })
      expect(prepared.reload.review_reasons.map { |entry| entry["code"] }).not_to include("translation_incomplete")
      expect(translation.reload.input_fingerprint).to eq("b" * 64)
    end

    it "hands one language back without its words, and makes the translation due where the line is one it writes" do
      decisions.correct_version_lines({ "Combo" => "Both of them" }, "de" => { "A" => "Der Alte", "Combo" => "Beide" })

      expect(decisions.unlock_version_line("Combo", language: "de")).to be(true)
      expect(fields("Combo")).to eq([ nil, { "text" => "manual" }, %w[text] ])
      expect(translation.reload.input_fingerprint).to eq("b" * 64)

      expect(decisions.unlock_version_line("A", language: "de")).to be(true)
      expect(fields).to eq([ { "fr" => { "text" => "Le Tokomaki", "of" => "Tokomaki" } }, { "text" => "supplier", "translation_fr" => "model" }, [] ])
      expect(translation.reload.input_fingerprint).to be_nil
      expect(prepared.decisions.order(:id).last).to have_attributes(action: "unlock_version_line", details: { "label" => "A", "language" => "de" })

      [ [ "A", "de" ], [ "A", "it" ], [ "Z", "de" ] ].each { |label, language| expect(decisions.unlock_version_line(label, language: language)).to be(false) }
    end
  end

  it "changes nothing while another process is preparing the product" do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")

    expect { decisions.correct_version_lines("B" => "Sufolaki") }.to raise_error(Imports::Busy)
    expect { decisions.unlock_version_line("A") }.to raise_error(Imports::Busy)

    expect(rows.keys).to eq(%w[A])
    expect(prepared.decisions).to be_empty
  ensure
    other&.close
  end
end
