require "rails_helper"

# The takeover (#76): Heroku's values in effect, copied once, by an owner.
RSpec.describe FeedSettings::Takeover do
  let(:heroku) { { "SYNC_MAX_PAGES" => " 7 ", "SYNC_EXTRA_PAGES" => "45", "IMPORT_AUTOMATION" => " Dry_Run ", "FEEDS_PUBLIC" => "yes" } }

  def take_over(by, password: nil)
    takeover = described_class.new(by: by, password: password)
    takeover.call(basis: takeover.basis)
  end

  # Review of #76, fix 8: the password is Save's to check; with an owner
  # switch among the values, a wrong or missing one copies nothing at all.
  it "copies what the page accepts with the owner's password, owner switches included, and says what stays in Heroku" do
    owner = create_owner
    with_environment(heroku) do
      [ nil, "wrong-horse-battery-staple" ].each do |password|
        outcome = take_over(owner, password: password)
        expect(outcome).to have_attributes(copied: [], skipped: [], refusal: FeedSettings::Reauth::WRONG)
      end
      expect(Setting.count + SettingChange.count).to eq(0)
      expect(ReauthFailure.where(admin_user: owner).count).to eq(2)

      outcome = take_over(owner, password: AdminHelpers::ADMIN_PASSWORD)
      expect(outcome.copied).to contain_exactly("FEEDS_PUBLIC", "IMPORT_AUTOMATION", "SYNC_MAX_PAGES")
      expect(outcome.skipped.to_h.keys).to eq([ "SYNC_EXTRA_PAGES" ])
      expect(Setting.order(:key).pluck(:key, :value)).to eq([ %w[FEEDS_PUBLIC true], %w[IMPORT_AUTOMATION dry_run], %w[SYNC_MAX_PAGES 7] ])
      expect(take_over(owner, password: AdminHelpers::ADMIN_PASSWORD).copied).to eq([])
    end
  end

  it "needs no password where no owner switch is among the values" do
    owner = create_owner
    with_environment("SYNC_MAX_PAGES" => "7") do
      expect(take_over(owner).copied).to eq(%w[SYNC_MAX_PAGES])
    end
    expect(ReauthFailure.count).to eq(0)
  end

  it "copies nothing for an administrator who is not an owner, or a task" do
    with_environment(heroku) do
      expect(take_over(create(:admin_user)).copied).to eq([])
      expect(take_over("operator").copied).to eq([])
    end

    expect(Setting.count + SettingChange.count).to eq(0)
  end

  it "copies nothing where the list changed since its basis was taken" do
    owner = create_owner
    with_environment(heroku) do
      takeover = described_class.new(by: owner, password: AdminHelpers::ADMIN_PASSWORD)
      basis = takeover.basis
      with_environment("SYNC_DETAIL_LIMIT" => "30") { expect(takeover.call(basis: basis)).to have_attributes(stale: true, copied: []) }
    end

    expect(Setting.count).to eq(0)
  end
end
