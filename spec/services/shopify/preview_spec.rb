require "rails_helper"

# When a write from the admin interface may rest on the dry run a person
# looked at: only while nothing has changed since.
RSpec.describe Shopify::Preview do
  let(:prepared) { create(:prepared_product, state: "ready") }
  let(:now) { Time.current }
  let(:planned_step) { { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } }

  def push(at: now - 1.minute, **attributes)
    travel_to(at) do
      prepared.shop_pushes.create!(
        { action: "create", dry_run: true, status: "planned", started_by: "owner@example.com", steps: [ planned_step ], plan_digest: "d", finished_at: Time.current }.merge(attributes)
      )
    end
  end

  def refusal(preview) = described_class.refusal(preview, prepared, now: now)

  it "lets a write rest on the latest dry run of the product that found something to send and nothing in the way" do
    expect(refusal(push)).to be_nil
  end

  it "needs a dry run of this product" do
    expect(refusal(nil)).to eq("There is no dry run of this product yet. Press \"Read the shop (dry run)\" first.")
    expect(refusal(push(dry_run: false, status: "done"))).to eq("That is not a dry run of this product.")
    other = create(:prepared_product).shop_pushes.create!(dry_run: true, status: "planned", started_by: "owner@example.com", steps: [ planned_step ], finished_at: now)
    expect(refusal(other)).to eq("That is not a dry run of this product.")
  end

  it "needs a dry run a person asked for: one of the scheduled run is a report, never what a write rests on" do
    scheduled = push(started_by: Imports::Automation::BY)

    expect(refusal(scheduled)).to eq("The scheduled run made this dry run, not you. Make one yourself first.")
    expect(described_class.refusal_with_plan(scheduled, prepared, now: now)).to eq(described_class::SCHEDULED)
  end

  # #28: the scheduled run writes in the stage drafts, and only on a dry run
  # it made itself; a person's write still rests on a person's dry run only.
  it "carries the write of whoever made it: the scheduled run's its own, a person's theirs" do
    scheduled = push(started_by: Imports::Automation::BY)
    persons = push(started_by: "owner@example.com", at: now - 30.seconds)

    expect(described_class.refusal(scheduled, prepared, now: now, by: "owner@example.com")).to eq(described_class::SCHEDULED)
    expect(described_class.refusal(persons, prepared, now: now, by: Imports::Automation::BY)).to eq(described_class::PERSONS)
    expect(described_class.refusal(persons, prepared, now: now, by: " Scheduled  RUN ")).to eq(described_class::PERSONS)
    expect(described_class.refusal(persons, prepared, now: now, by: "owner@example.com")).to be_nil
    expect(described_class.refusal(persons, prepared, now: now)).to be_nil

    own = push(started_by: Imports::Automation::BY, at: now - 10.seconds)
    expect(described_class.refusal(own, prepared, now: now, by: Imports::Automation::BY)).to be_nil
    expect(described_class.refusal(own, prepared, now: now)).to eq(described_class::SCHEDULED)
    # Everything else holds for both: a later push replaces it, a blocked one carries nothing.
    expect(described_class.refusal(scheduled, prepared, now: now, by: Imports::Automation::BY)).to eq("There is a newer dry run or push of this product. Use the latest one.")
    expect(described_class.refusal(push(started_by: Imports::Automation::BY, status: "blocked"), prepared, now: now, by: Imports::Automation::BY)).to eq(
      "The dry run found something in the way. Do what stands under \"Pushes\", then make the dry run again."
    )
  end

  it "needs a preview that found nothing in the way and something to send" do
    expect(refusal(push(status: "blocked"))).to eq("The dry run found something in the way. Do what stands under \"Pushes\", then make the dry run again.")
    expect(refusal(push(steps: [ { "name" => "selling_plan", "status" => "ok" } ]))).to eq("The dry run found nothing to send. There is nothing to do.")
    expect(refusal(push(steps: []))).to eq("The dry run found nothing to send. There is nothing to do.")
  end

  it "is replaced by any later push of the product, a dry run or a write" do
    preview = push
    push

    expect(refusal(preview)).to eq("There is a newer dry run or push of this product. Use the latest one.")
  end

  it "holds for thirty minutes" do
    expect(refusal(push(at: now - 29.minutes))).to be_nil
    expect(refusal(push(at: now - 31.minutes))).to eq("The dry run is older than 30 minutes. Make the dry run again.")
  end

  # #76: the shop's domain saved, taken over or cleared on the settings page after the preview.
  it "ends with a change of the shop's domain on the settings page, and with no other setting's" do
    preview = push
    owner = create_owner
    confirmed_save("SYNC_MAX_PAGES", "12", owner: owner)
    expect(refusal(preview)).to be_nil

    confirmed_save("SHOPIFY_SHOP_DOMAIN", "test-shop.myshopify.com", owner: owner)

    expect(refusal(preview)).to eq(described_class::DOMAIN_CHANGED)
    expect(refusal(push(at: Time.current + 1.second))).to be_nil
  end

  it "ends with any decision about the product, also one that changes nothing it would write" do
    preview = push
    prepared.decisions.create!(action: "flag", decided_by: "owner@example.com", details: {}, created_at: now)

    expect(refusal(preview)).to eq("Somebody changed something on this page after the dry run. Make the dry run again.")
  end

  it "waits while a preparation of the product is queued" do
    preview = push
    prepared.update_columns(run_requested_at: now)

    expect(refusal(preview)).to eq("The product is being prepared. Wait until that is done, then make the dry run again.")
  end

  it "is changed when the plan would write something else, or when the preview recorded no plan" do
    plan = instance_double(Shopify::ProductPlan::Plan, digest: "d")

    expect(described_class.changed?(push, plan)).to be(false)
    expect(described_class.changed?(push(plan_digest: "e"), plan)).to be(true)
    expect(described_class.changed?(push(plan_digest: nil), plan)).to be(true)
  end
end
