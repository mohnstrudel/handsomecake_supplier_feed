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
  end
end
