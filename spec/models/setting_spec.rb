require "rails_helper"

# A value saved for a setting (#76). The model refuses what the page
# refuses, and a write outside FeedSettings::Save.
RSpec.describe Setting do
  it "takes a value the page accepts for a setting the page takes" do
    expect(described_class.new(key: "SYNC_MAX_PAGES", value: "4", saved_by: "owner@example.com")).to be_valid
  end

  it "refuses a secret, a name the registry does not have, and a value the page refuses" do
    secret = described_class.new(key: "OPENAI_API_KEY", value: "sk-x", saved_by: "owner@example.com")
    expect(secret).not_to be_valid
    expect(secret.errors[:key]).to eq([ "is not a setting the page takes" ])

    expect(described_class.new(key: "NO_SUCH_SETTING", value: "1", saved_by: "owner@example.com")).not_to be_valid
    expect(described_class.new(key: "SYNC_MAX_PAGES", value: "31", saved_by: "owner@example.com")).not_to be_valid
  end

  it "refuses a secret in the database as well, past the model" do
    expect { described_class.insert_all!([ { key: "SHOPIFY_CLIENT_SECRET", value: "x", saved_by: "x", created_at: Time.current, updated_at: Time.current } ]) }
      .to raise_error(ActiveRecord::StatementInvalid, /settings_hold_no_secret/)
  end
end

RSpec.describe SettingChange do
  # A row as FeedSettings::Save writes it, inside its writing scope (#76, part 2: the model refuses a row written elsewhere).
  def change(**attributes)
    FeedSettings::Save.new(by: "spec").send(:writing) { written(**attributes) }
  end

  def written(**attributes)
    described_class.create!({ key: "SYNC_MAX_PAGES", action: "saved", old_value: "10", new_value: "4", source_before: "default",
                              source_after: "page", changed_by: "owner@example.com" }.merge(attributes))
  end

  it "is written by FeedSettings::Save only" do
    expect { written }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { Setting.create!(key: "SYNC_MAX_PAGES", value: "4", saved_by: "owner@example.com") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(described_class.count + Setting.count).to eq(0)
  end

  it "is kept as it was written: never changed, never deleted" do
    row = change

    expect { row.update!(new_value: "5") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(described_class.find(row.id).new_value).to eq("4")
  end

  it "keeps no personal value and no secret" do
    expect { change(key: "REPORT_TO", values_kept: false, new_value: "someone@example.com") }
      .to raise_error(ActiveRecord::StatementInvalid, /setting_changes_personal_values_not_kept/)
    expect { change(key: "SMTP_PASSWORD") }.to raise_error(ActiveRecord::StatementInvalid, /setting_changes_hold_no_secret/)
    expect(change(key: "REPORT_TO", values_kept: false, old_value: nil, new_value: nil)).to be_persisted
  end

  it "knows its actions and sources" do
    expect { change(action: "deleted") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { change(source_after: "somewhere") }.to raise_error(ActiveRecord::RecordInvalid)
  end
end
