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
    expect { decisions.correct_version_lines("Exclusive" => "Extra bust") }.to raise_error(Imports::Error, /No variant of the product holds "Exclusive"/)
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
