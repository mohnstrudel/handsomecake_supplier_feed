require "rails_helper"

# A dry run nobody clicked for (#97): what a person's POST about a product
# queues, and each case in which it queues none.
RSpec.describe Shopify::AutoPreview do
  include ShopifyHelpers
  include ActiveJob::TestHelper

  # What an example queued is not the next example's: nothing clears the test adapter here.
  after { ActiveJob::Base.queue_adapter.enqueued_jobs.clear }

  let(:prepared) { create(:prepared_product, state: "ready", eligibility: "eligible") }
  let(:by) { "anna@example.com" }
  let(:now) { Time.current }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

  around { |example| with_env(configured) { example.run } }

  def digest = Shopify::ProductPlan.call(prepared).digest

  # A push of the product as the database holds it now, a minute ago unless told otherwise.
  def push(at: now - 1.minute, **attributes)
    travel_to(at) do
      prepared.shop_pushes.create!({ action: "create", dry_run: true, status: "planned", started_by: by, plan_digest: digest, finished_at: Time.current }.merge(attributes))
    end
  end

  def request(**options) = described_class.request(prepared, by: by, now: now, **options)
  def reason(**options) = described_class.reason(prepared, by: by, now: now, **options)

  it "queues the dry run of the button: a request of the person, and the job that reads the shop" do
    made = nil
    expect { made = request }.to have_enqueued_job(ShopPreviewJob).exactly(:once)

    # Marked as nobody's click: it is the button's dry run in everything but what it lifts (Shopify::PushAndActivate.doubt).
    expect(made).to have_attributes(dry_run: true, automatic: true, activate: false, maintain: false, requested_by: by, started_at: nil, confirms_id: nil)
    expect(ShopPushRequest.sole).to eq(made)
    expect(enqueued_jobs.sole["arguments"]).to eq([ made.id ])
    expect(ShopPush.count).to eq(0)
  end

  it "queues one for a POST and none for the next while the first waits or runs" do
    request
    expect { expect(request).to be_nil }.not_to have_enqueued_job(ShopPreviewJob)
    expect(reason).to eq(:busy)

    ShopPushRequest.sole.claim!
    expect(reason).to eq(:busy)
  end

  it "is not kept from it by a request nobody took up or finished within ten minutes" do
    prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: now - 11.minutes)

    expect(reason).to be_nil
  end

  it "queues none without a person: no name, and never under the scheduled run's" do
    expect(described_class.request(prepared, by: nil)).to be_nil
    expect(described_class.request(prepared, by: " ")).to be_nil
    expect(described_class.request(prepared, by: Imports::Automation::BY)).to be_nil
    expect(described_class.reason(prepared, by: " Scheduled  RUN ")).to eq(:nobody)
    expect(described_class.request(nil, by: by)).to be_nil
    expect(ShopPushRequest.count).to eq(0)
  end

  it "queues none while Shopify is not configured" do
    with_environment("SHOPIFY_ADMIN_TOKEN" => nil) { expect(request).to be_nil }
    with_environment("SHOPIFY_ADMIN_TOKEN" => nil) { expect(reason).to eq(:not_configured) }
  end

  it "queues none for a product that is held, not ready or not eligible" do
    prepared.update!(hold: "paused")
    expect(reason).to eq(:not_ready)
    prepared.update!(hold: nil, state: "review")
    expect(reason).to eq(:not_ready)
    prepared.update!(state: "ready", eligibility: "excluded")
    expect(reason).to eq(:not_ready)
    expect(request).to be_nil
  end

  it "queues none while a preparation of the product waits: its end asks again" do
    prepared.update_columns(run_requested_at: now - 1.minute)

    expect(reason).to eq(:being_prepared)
    expect(request).to be_nil
  end

  describe "the latest push" do
    it "keeps a dry run from being queued while it is a person's dry run that still shows the product as it is" do
      push

      expect(reason).to eq(:fresh)
      expect(request).to be_nil
    end

    it "does so also where it found something in the way: the POST that settles it is a decision after it" do
      blocked = push(status: "blocked", problems: [ { "code" => "title_in_shop", "detail" => "…", "blocks" => true } ])
      expect(reason).to eq(:fresh)

      prepared.decisions.create!(action: "declare_other_statue", decided_by: by, details: {}, created_at: blocked.created_at + 20.seconds)
      expect(reason).to be_nil
    end

    it "does not where the scheduled run made it" do
      push(started_by: Imports::Automation::BY)

      expect(reason).to be_nil
    end

    it "does not once it is older than a preview may be confirmed in" do
      push(at: now - Shopify::Preview::MAX_AGE - 1.second)
      expect(reason).to be_nil
    end

    it "does not where the plan would write something else by now, or it recorded no plan" do
      push(plan_digest: "another")
      expect(reason).to be_nil

      push(at: now - 30.seconds, plan_digest: nil, action: nil, status: "blocked")
      expect(reason).to be_nil
    end

    it "does not where the shop's domain was changed on the settings page after it" do
      push
      expect(reason).to eq(:fresh)

      confirmed_save("SHOPIFY_SHOP_DOMAIN", ShopifyHelpers::SHOP, owner: create_owner)

      expect(reason).to be_nil
    end

    it "does not where it is a write" do
      push(dry_run: false, status: "done")
      expect(reason).to be_nil
    end

    # A preparation that ends after a person checked the stock, or a draft for
    # its activation, leaves that dry run the product's latest push.
    it "does where it is a person's dry run of another kind that still shows the product as it is: of the stock, or of an activation" do
      push(at: now - 40.seconds, action: "maintain")
      expect(reason).to eq(:fresh)
      expect { expect(request).to be_nil }.not_to have_enqueued_job

      push(at: now - 30.seconds, action: "activate")
      expect(reason).to eq(:fresh)

      # The scheduled run's is not a person's, and an old one shows nothing.
      push(at: now - 20.seconds, action: "maintain", started_by: Imports::Automation::BY)
      expect(reason).to be_nil
    end
  end

  describe "of an activation" do
    def link(origin) = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: origin, linked_by: by)

    it "is queued for a product the import created, as its own kind of request" do
      link("created")

      expect(request(activate: true)).to have_attributes(dry_run: true, activate: true, requested_by: by)
    end

    it "is not queued for a product the shop had, nor for one the shop does not have" do
      expect(reason(activate: true)).to eq(:not_ours)
      link("existing")
      expect(prepared.reload.shop_product).to be_existing
      expect(described_class.reason(prepared, by: by, now: now, activate: true)).to eq(:not_ours)
      expect(described_class.request(prepared, by: by, now: now, activate: true)).to be_nil
    end

    it "is kept back by a person's fresh dry run, of the activation or of a push, and not by the write it follows" do
      link("created")
      prepared.reload
      push(dry_run: false, status: "done")
      expect(reason(activate: true)).to be_nil

      push(at: now - 40.seconds)
      expect(reason(activate: true)).to eq(:fresh)
      push(at: now - 30.seconds, action: "activate")
      expect(reason(activate: true)).to eq(:fresh)
    end
  end

  # AGENTS.md: a dry run nobody clicked for is queued by a person's POST
  # about that product and by the scheduled run, and by nothing else.
  it "is called by the admin controllers' POSTs and by the two jobs a person's POST queues, and by nothing else" do
    relative = ->(file) { Pathname(file).relative_path_from(Rails.root).to_s }
    sources = Dir[Rails.root.join("{app,lib,config}/**/*.{rb,rake,erb,yml,js}")]
    callers = sources.select { |file| File.read(file).match?(/AutoPreview\s*\.\s*request/) }.map(&relative) - [ "app/services/shopify/auto_preview.rb" ]

    expect(callers.sort).to eq(%w[
      app/controllers/admin/preparations_controller.rb app/controllers/admin/shop_controller.rb app/jobs/product_preparation_job.rb app/jobs/shop_push_job.rb
    ])
    # Each names the person: the session's administrator, or who the job was queued for.
    callers.each { |file| expect(File.read(Rails.root.join(file)).scan(/AutoPreview\.request\([^\n]*/)).to all(match(/by: (current_admin\.email|by|request\.requested_by)\b/)) }
    # No GET of the two controllers reaches it, and the scheduled run does not know it.
    expect(sources.select { |file| file.include?("imports/automation") || file.end_with?("recurring.yml") }.map { |file| File.read(file) }).to all(satisfy { |source| source.exclude?("AutoPreview") })
  end
end
