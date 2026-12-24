require "rails_helper"

RSpec.describe AdminUser do
  describe "access granted to OAuth clients" do
    let(:admin) { create(:admin_user) }
    let(:client) { create(:oauth_application) }
    let!(:token) { Doorkeeper::AccessToken.create!(application: client, resource_owner_id: admin.id, scopes: "feed:read", expires_in: 3600, use_refresh_token: true) }
    let!(:grant) do
      Doorkeeper::AccessGrant.create!(application: client, resource_owner_id: admin.id, scopes: "feed:read", expires_in: 300, redirect_uri: McpHelpers::REDIRECT_URI)
    end

    it "is revoked when the password changes" do
      admin.update!(password: "another-long-passphrase-2026")

      expect(token.reload).to be_revoked
      expect(grant.reload).to be_revoked
    end

    it "is revoked when the password is set again by the admin:create task, even to the same value" do
      described_class.find(admin.id).update!(password: "correct-horse-battery-staple")

      expect(token.reload).to be_revoked
    end

    it "survives other changes to the account" do
      admin.update!(last_sign_in_at: Time.current, email: "renamed@example.com")

      expect(token.reload).not_to be_revoked
      expect(grant.reload).not_to be_revoked
    end

    it "does not touch what other administrators granted" do
      other = Doorkeeper::AccessToken.create!(application: client, resource_owner_id: create(:admin_user).id, scopes: "feed:read", expires_in: 3600)

      admin.update!(password: "another-long-passphrase-2026")

      expect(other.reload).not_to be_revoked
    end

    it "is deleted with the account" do
      admin.destroy!

      expect(Doorkeeper::AccessToken.exists?(token.id)).to be(false)
      expect(Doorkeeper::AccessGrant.exists?(grant.id)).to be(false)
      expect(Doorkeeper::Application.exists?(client.id)).to be(true)
    end

    it "is deleted with the account even when the row is removed in the database" do
      described_class.where(id: admin.id).delete_all

      expect(Doorkeeper::AccessToken.exists?(token.id)).to be(false)
    end
  end

  # The interface's ground (#111; docs/design/README.md, "The ground").
  it "has Cream as its ground until the person chooses, and one of three then" do
    expect(described_class.new.ground).to eq("cream")
    expect(described_class::GROUNDS.map { |ground| build(:admin_user, ground: ground) }).to all(be_valid)
    expect(build(:admin_user, ground: "midnight")).not_to be_valid
    expect(build(:admin_user, ground: nil)).not_to be_valid
  end
end
