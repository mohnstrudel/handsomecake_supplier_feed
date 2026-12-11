require "rails_helper"

# The wordings of the description instructions a person saved (docs/AI.md,
# "The description prompt"): rows are only added, the latest is in use, and
# the database refuses what the model refuses.
RSpec.describe DescriptionInstruction do
  let(:built_in) { Ai::Prompts::ProductCopy::BUILT_IN }
  let(:wording) { built_in.with(paragraph_guidance: "in 4 to 6 sentences. Tell what the scene shows.", paragraph_min_words: 100, paragraph_max_words: 140) }

  def save_text(wording = self.wording, by: "owner@example.com", **changes)
    described_class.create!(wording.to_h.merge(action: "saved", saved_by: by, **changes))
  end

  def problems(**changes) = described_class.new(wording.to_h.merge(action: "saved", saved_by: "owner@example.com", **changes)).tap(&:validate).errors.full_messages

  describe "the text in use" do
    it "is the built-in text while nobody saved one" do
      expect(described_class.latest).to be_nil
      expect(described_class.wording_in_use).to eq(built_in)
      expect(described_class.wording_in_use.version).to eq("1")
    end

    it "is the latest text saved, and its version identifies it" do
      save_text(built_in.with(audience: "for anyone."))
      latest = save_text

      expect(described_class.wording_in_use).to eq(wording)
      expect(latest.version).to eq(wording.version).and match(/\A1\+\h{12}\z/)
    end

    it "is the built-in text again after a person went back to it, and the history keeps both" do
      saved = save_text
      back = described_class.create!(action: "built_in", saved_by: "owner@example.com")

      expect(described_class.wording_in_use).to eq(built_in)
      expect(back.wording).to eq(built_in)
      expect(described_class.recent).to eq([ back, saved ])
    end

    it "is an earlier text again when it is used again, with the version it had" do
      earlier = save_text
      save_text(built_in.with(audience: "for anyone."))
      again = described_class.create!(earlier.wording.to_h.merge(action: "reused", reused_from: earlier, saved_by: "someone@example.com"))

      expect(described_class.wording_in_use).to eq(earlier.wording)
      expect(again.version).to eq(earlier.version)
      expect(again.reused_from).to eq(earlier)
    end

    it "has the same version when the same text is saved twice, and another one when a number changes" do
      first = save_text
      second = save_text(by: "someone@example.com")
      third = save_text(wording.with(max_features: 4))

      expect(second.version).to eq(first.version)
      expect(third.version).not_to eq(first.version)
    end
  end

  describe "what is stored" do
    it "keeps a wording as typed, with plain line breaks and without control characters or surrounding space" do
      row = save_text(wording.with(audience: "  for collectors.\r\nWarm, never pushy.\u0007  \n", heading_guidance: "\tshort.\r"))

      expect(row.reload).to have_attributes(audience: "for collectors.\nWarm, never pushy.", heading_guidance: "short.")
    end

    it "is never changed and never removed" do
      row = save_text

      expect { row.update!(audience: "for anyone.") }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { row.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(row.reload.audience).to eq(wording.audience)
    end
  end

  describe "validation" do
    it "takes a wording within its bounds" do
      expect(problems).to be_empty
      expect(problems(heading_max_characters: 20, paragraph_min_words: 190, paragraph_max_words: 200, max_features: 10)).to be_empty
      expect(problems(audience: "x" * 1_000)).to be_empty
    end

    it "refuses an empty part, also one of spaces only" do
      expect(problems(audience: "", heading_guidance: " \r\n\t ")).to eq([ "Who the text is for, and how it sounds: write something.", "The heading: write something." ])
      expect(problems(features_guidance: nil)).to eq([ "The features: write something." ])
    end

    it "refuses a part longer than 1,000 characters" do
      expect(problems(paragraph_guidance: "x" * 1_001)).to eq([ "The paragraph: at most 1,000 characters (it has 1,001)." ])
    end

    it "refuses numbers outside their bounds, and numbers that are not whole" do
      expect(problems(heading_max_characters: 19)).to eq([ "Length of the heading: a whole number of characters from 20 to 120." ])
      expect(problems(heading_max_characters: "70.5")).to eq([ "Length of the heading: a whole number of characters from 20 to 120." ])
      expect(problems(paragraph_min_words: "many")).to eq([ "Words of the paragraph: whole numbers from 20 to 200." ])
      expect(problems(paragraph_max_words: 201)).to eq([ "Words of the paragraph: whole numbers from 20 to 200." ])
      expect(problems(max_features: 0)).to eq([ "Number of features: a whole number from 1 to 10." ])
      expect(problems(max_features: "")).to eq([ "Number of features: a whole number from 1 to 10." ])
    end

    it "refuses a range of words that runs backwards or is too narrow to hit" do
      message = "Words of the paragraph: the second number is at least 10 above the first. A model does not hit an exact count, and the count is checked."

      expect(problems(paragraph_min_words: 90, paragraph_max_words: 80)).to eq([ message ])
      expect(problems(paragraph_min_words: 80, paragraph_max_words: 89)).to eq([ message ])
      expect(problems(paragraph_min_words: 80, paragraph_max_words: 90)).to be_empty
    end

    it "takes no wording with the way back to the built-in text, and none without a name" do
      expect(described_class.new(action: "built_in", saved_by: "owner@example.com", audience: "for anyone.")).not_to be_valid
      expect(described_class.new(action: "built_in", saved_by: "")).not_to be_valid
      expect(described_class.new(action: "built_in", saved_by: "owner@example.com")).to be_valid
      expect(described_class.new(wording.to_h.merge(action: "reused", saved_by: "owner@example.com"))).not_to be_valid
      expect(described_class.new(wording.to_h.merge(action: "deleted", saved_by: "owner@example.com"))).not_to be_valid
    end
  end

  describe "the database" do
    def insert(**changes)
      described_class.new(wording.to_h.merge(action: "saved", saved_by: "owner@example.com", created_at: Time.current, **changes)).save!(validate: false)
    end

    it "refuses a row the model would refuse" do
      [
        { action: "deleted" }, { action: "built_in" }, { audience: nil }, { audience: " \n " }, { paragraph_guidance: "x" * 1_001 },
        { heading_max_characters: 121 }, { paragraph_min_words: 80, paragraph_max_words: 85 }, { max_features: 11 }, { action: "reused" }
      ].each do |changes|
        expect { insert(**changes) }.to raise_error(ActiveRecord::StatementInvalid, /check constraint/), "accepted #{changes.inspect}"
      end
      expect(described_class.count).to eq(0)
    end

    it "takes the way back to the built-in text without a wording" do
      described_class.new(action: "built_in", saved_by: "owner@example.com", created_at: Time.current).save!(validate: false)

      expect(described_class.sole).to be_built_in
    end

    it "refuses rules, a first rule and a model the model would refuse, and a way back that carries any of them" do
      [
        { draws_on: "anything" }, { rules: Array.new(13) { |index| "Rule #{index}." }.join("\n") }, { rules: "Fine.\n#{'x' * 251}" },
        { model: "gpt 6" }, { model: "gpt-#{'6' * 100}" }
      ].each do |changes|
        expect { insert(**changes) }.to raise_error(ActiveRecord::StatementInvalid, /check constraint/), "accepted #{changes.inspect}"
      end
      [ { model: "gpt-6-luna" }, { material_in_data: false }, { rules: "" } ].each do |changes|
        expect { described_class.new(action: "built_in", saved_by: "owner@example.com", created_at: Time.current, **changes).save!(validate: false) }
          .to raise_error(ActiveRecord::StatementInvalid, /check constraint/), "accepted a way back with #{changes.inspect}"
      end
      expect(described_class.count).to eq(0)

      insert(rules: Array.new(12) { |index| "Rule #{index}." }.join("\n"), draws_on: "data_and_character", model: "gpt-6.1-terra")
      insert(rules: "x" * 250, material_in_data: true)
      insert(rules: "")
      expect(described_class.count).to eq(3)
    end
  end

  # Owner, 2026-12-10 (#42): the rules, the material and the model are a person's too.
  describe "the parts that came later" do
    # The wording of spec/services/ai/prompts/product_copy_spec.rb, whose version on main (97be05b) was this.
    let(:earlier_wording) do
      built_in.with(
        audience: "for collectors who know every edition. Warm, never pushy.", paragraph_guidance: "in 4 to 6 sentences. Tell what the scene shows.",
        heading_max_characters: 40, paragraph_min_words: 100, paragraph_max_words: 140, max_features: 3
      )
    end

    before { seed_ai_prices }

    it "are none in a row saved before them, which keeps its instructions and its version" do
      values = earlier_wording.to_h.slice(*(Ai::Prompts::ProductCopy::TEXTS + Ai::Prompts::ProductCopy::NUMBERS))
      described_class.new(values.merge(action: "saved", saved_by: "owner@example.com", created_at: 1.day.ago)).save!(validate: false)
      row = described_class.sole

      expect(row.attributes.slice("draws_on", "rules", "material_in_data", "model")).to eq("draws_on" => nil, "rules" => nil, "material_in_data" => nil, "model" => nil)
      expect(row.wording).to eq(earlier_wording)
      expect(row.wording).to have_attributes(draws_on: "data", rules: built_in.rules, material_in_data: false)
      expect(row.version).to eq("1+e6f84c6c84fb")
      expect(Digest::SHA256.hexdigest(row.wording.instructions)).to eq("e397160a89afb11e6baec69db9227257904637e573c0e9242ce6893495984df4")
      expect(described_class.in_use).to have_attributes(wording: earlier_wording, model: "gpt-6-luna", row: row)
    end

    it "are stored as they were chosen, and make another version" do
      chosen = wording.with(draws_on: "data_and_character", rules: "No prices.\nMention the sculptor.", material_in_data: true)
      row = save_text(chosen, model: "gpt-6.1-terra")

      expect(row.reload).to have_attributes(draws_on: "data_and_character", rules: "No prices.\nMention the sculptor.", material_in_data: true, model: "gpt-6.1-terra")
      expect(row.wording).to eq(chosen)
      expect(row.version).not_to eq(wording.version)
      expect(described_class.in_use).to have_attributes(wording: chosen, model: "gpt-6.1-terra")
    end

    it "keep a rule to a line, without list marks, empty lines, control characters or the space around them" do
      row = save_text(wording.with(rules: "  - No prices.\r\n\r\n* Plain text.\u0007  \n\t• Short sentences.\n"))

      expect(row.reload.rules).to eq("No prices.\nPlain text.\nShort sentences.")
      expect(save_text(wording.with(rules: " \r\n ")).reload.rules).to eq("")
    end

    it "refuse a first rule that is not one of the two, and rules beyond their bounds" do
      expect(problems(draws_on: "anything")).to eq([ "What the text may draw on: choose one of the two." ])
      expect(problems(rules: Array.new(13) { |index| "Rule #{index}." }.join("\n"))).to eq([ "Further rules: at most 12 (there are 13)." ])
      expect(problems(rules: "x" * 251)).to eq([ "Further rules: at most 250 characters each (rule 1 has more)." ])
      expect(problems(rules: "")).to be_empty
    end

    it "take the built-in value of a part a form did not send" do
      row = described_class.create!(wording.to_h.merge(action: "saved", saved_by: "owner@example.com", draws_on: nil, rules: nil, material_in_data: nil))

      expect(row.wording).to eq(wording)
    end
  end

  # Owner, 2026-12-11 (#44): the model that writes the description may see the product's photos.
  describe "the photos" do
    before { seed_ai_prices }

    # A text saved with the parts of #42, before the photos were one of them. Its version and instructions on
    # main (0662886) are pinned in spec/services/ai/prompts/product_copy_spec.rb.
    it "are not shown by a row saved before them, which keeps its instructions and its version" do
      earlier = built_in.with(
        audience: "for collectors who know every edition. Warm, never pushy.", paragraph_guidance: "in 4 to 6 sentences. Tell what the scene shows.",
        heading_max_characters: 40, paragraph_min_words: 100, paragraph_max_words: 140, max_features: 3,
        draws_on: "data_and_character", rules: "No prices.\nMention the sculptor.", material_in_data: true
      )
      values = earlier.to_h.except(:photos_in_data)
      described_class.new(values.merge(action: "saved", saved_by: "owner@example.com", model: "gpt-6.1-terra", created_at: 1.day.ago)).save!(validate: false)
      row = described_class.sole

      expect(row.photos_in_data).to be_nil
      expect(row.wording).to eq(earlier).and(have_attributes(photos_in_data: false))
      expect(row.version).to eq("1+0917adc62f09")
      expect(Digest::SHA256.hexdigest(row.wording.instructions)).to eq("9924c67dc6c3fbce785e7b0ae326b158dde63c0208443f83ebe28f7a3f5e16f3")
    end

    it "are stored as chosen, make another version, and add the paragraph about them to the instructions" do
      row = save_text(wording.with(photos_in_data: true))

      expect(row.reload.photos_in_data).to be(true)
      expect(row.wording).to eq(wording.with(photos_in_data: true))
      expect(row.version).not_to eq(wording.version)
      expect(row.wording.instructions).to include(Ai::Prompts::ProductCopy::PHOTOS)
      expect(described_class.in_use.wording.photos_in_data).to be(true)
      expect(save_text(wording.with(photos_in_data: false)).wording.instructions).to eq(wording.instructions)
    end

    it "are never carried by the way back to the built-in text" do
      expect(described_class.new(action: "built_in", saved_by: "owner@example.com", photos_in_data: false)).not_to be_valid
      [ false, true ].each do |value|
        expect { described_class.new(action: "built_in", saved_by: "owner@example.com", created_at: Time.current, photos_in_data: value).save!(validate: false) }
          .to raise_error(ActiveRecord::StatementInvalid, /check constraint/), "accepted a way back with photos_in_data #{value}"
      end
      expect(described_class.count).to eq(0)
    end
  end

  describe "the model" do
    before { seed_ai_prices }

    it "is the configured one while no row names one: for none, the way back, and a text saved as configured" do
      expect(described_class.model_in_use).to eq("gpt-6-luna")
      save_text(model: "")
      expect(described_class.latest.model).to be_nil
      expect(described_class.model_in_use).to eq("gpt-6-luna")
      with_env("AI_CONTENT_MODEL" => "gpt-6.2-sol") { expect(described_class.model_in_use).to eq("gpt-6.2-sol") }

      save_text(model: "gpt-6.1-terra")
      expect(described_class.model_in_use).to eq("gpt-6.1-terra")
      described_class.create!(action: "built_in", saved_by: "owner@example.com")
      expect(described_class.model_in_use).to eq("gpt-6-luna")
    end

    it "is no part of the wording or its version" do
      first = save_text
      second = save_text(model: "gpt-6.2-astra")

      expect(second.wording).to eq(first.wording)
      expect(second.version).to eq(first.version)
    end

    it "has a price for today, or it is not saved" do
      expect(problems(model: "gpt-6.2-astra")).to be_empty
      expect(problems(model: "gpt-unknown")).to eq([ "The model: gpt-unknown has no price for today in config/ai_model_prices.yml. Choose one of the list." ])
      AiModelPrice.create!(provider: "openai", model: "gpt-later", valid_from: Date.current + 7, currency: "USD", input_per_million: 1, cached_input_per_million: 0,
                           cache_write_per_million: 1, output_per_million: 2)
      expect(problems(model: "gpt-later")).to eq([ "The model: gpt-later has no price for today in config/ai_model_prices.yml. Choose one of the list." ])
    end

    it "is never carried by the way back to the built-in text" do
      expect(described_class.new(action: "built_in", saved_by: "owner@example.com", model: "gpt-6-luna").tap(&:validate).errors.full_messages)
        .to eq([ "Going back to the built-in text carries no model: the model is then as configured." ])
      expect(described_class.new(action: "built_in", saved_by: "owner@example.com", material_in_data: false)).not_to be_valid
    end
  end
end
