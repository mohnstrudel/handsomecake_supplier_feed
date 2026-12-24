require "rails_helper"

# What a person asked for in the section "Shop". "Push & activate" (#97) is a write that confirms the product's
# latest push and names the digest of its plan; the table keeps that, whatever the application sends.
RSpec.describe ShopPushRequest do
  let(:prepared) { create(:prepared_product) }
  let(:push) { prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "create", started_by: "anna@example.com", finished_at: Time.current) }

  def request(**attributes)
    prepared.shop_push_requests.build(dry_run: false, confirms: push, shop_domain: "example.myshopify.com", requested_by: "anna@example.com", created_at: Time.current, **attributes)
  end

  # In a transaction of its own, so that a refused row leaves the example's transaction usable.
  def stored(row) = described_class.transaction(requires_new: true) { row.save!(validate: false) }

  it "takes \"Push & activate\" as a write that names the digest of its plan, and no other request names one" do
    expect(request(combined: true, plan_digest: "digest")).to be_valid
    expect(request(combined: true)).not_to be_valid
    expect(request(plan_digest: "digest")).not_to be_valid

    expect { stored(request(combined: true)) }.to raise_error(ActiveRecord::CheckViolation, /names_its_plan/)
    expect { stored(request(plan_digest: "digest")) }.to raise_error(ActiveRecord::CheckViolation, /names_its_plan/)
    dry_run = prepared.shop_push_requests.build(dry_run: true, combined: true, plan_digest: "digest", requested_by: "anna@example.com", created_at: Time.current)
    expect { stored(dry_run) }.to raise_error(ActiveRecord::CheckViolation, /push_and_activate_is_a_write/)
  end

  it "marks only a dry run as one nobody clicked for" do
    automatic = prepared.shop_push_requests.build(dry_run: true, automatic: true, requested_by: "anna@example.com", created_at: Time.current)
    expect { stored(automatic) }.not_to raise_error
    expect(described_class.new.automatic).to be(false)

    expect { stored(request(automatic: true)) }.to raise_error(ActiveRecord::CheckViolation, /only_a_dry_run_is_automatic/)
  end

  it "takes one click for one push shown, whatever kind of write confirms it" do
    stored(request(combined: true, plan_digest: "digest"))

    expect { stored(request(combined: true, plan_digest: "digest")) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect { stored(request) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(described_class.count).to eq(1)
  end

  it "is taken up once" do
    asked = request(combined: true, plan_digest: "digest").tap(&:save!)

    expect(asked.claim!).to be(true)
    expect(described_class.find(asked.id).claim!).to be(false)
  end
end
