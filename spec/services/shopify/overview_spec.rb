require "rails_helper"

# What the section "Shop" reads of "Push & activate" (#97), from the
# database alone: when the button is offered, what the page is told to do
# first, what the last one came to, and whether a push still shows the
# product as it is.
RSpec.describe Shopify::Overview do
  let(:prepared) { create(:prepared_product, state: "ready", eligibility: "eligible") }
  let(:by) { "anna@example.com" }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:released) { configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") }

  def overview = described_class.new(prepared.reload)
  def digest = Shopify::ProductPlan.call(prepared.reload).digest

  def push(**attributes)
    prepared.shop_pushes.create!({ dry_run: true, action: "create", status: "planned", started_by: by, plan_digest: digest, finished_at: Time.current,
                                   steps: [ { "name" => "create_product", "status" => "planned" } ] }.merge(attributes))
  end

  def clicked(basis, **attributes)
    prepared.shop_push_requests.create!({ dry_run: false, combined: true, confirms: basis, plan_digest: digest, shop_domain: ShopifyHelpers::SHOP, requested_by: by,
                                          created_at: Time.current }.merge(attributes))
  end

  before { allow(Shopify::ProductPlan).to receive(:plannable?).and_return(true) }

  describe "the button" do
    it "is offered where pushes from the pages are released, the shop is configured and no request waits" do
      push

      with_env(released) { expect(overview.chain_offered?).to be(true) }
      with_env(configured) { expect(overview.chain_offered?).to be(false) }
      with_env(released.except("SHOPIFY_ADMIN_TOKEN")) { expect(overview.chain_offered?).to be(false) }

      with_env(released) do
        prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current)
        expect(overview.chain_offered?).to be(false)
      end
    end

    it "is not offered where the offer refuses, and the page is told which dry run comes first: only where it can be asked for" do
      push
      push(dry_run: false, status: "failed")

      with_env(released) do
        expect(overview).to have_attributes(chain_offered?: false, chain_in_doubt?: true, chain_next: :read)
      end
      # Without the release the page offers no "Push & activate", and says nothing of a doubt about it.
      with_env(configured) { expect(overview).to have_attributes(chain_in_doubt?: false, chain_next: nil) }
      with_env(released.except("SHOPIFY_ADMIN_TOKEN")) { expect(overview.chain_next).to be_nil }
    end
  end

  describe "why the button is not offered" do
    let(:read) { Shopify::PushAndActivate::READ }

    it "is said where no sentence of a last run stands, or where that sentence sends to no dry run; never for an active product" do
      with_env(released) do
        push(status: "blocked", problems: [ { "code" => "title_in_shop", "detail" => "…", "blocks" => true } ])
        expect(overview.chain.refusal).to eq(Shopify::PushAndActivate::IN_THE_WAY)
        expect(overview.chain_refusal_said?(nil)).to be(true)
        expect(overview.chain_refusal_said?("The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute.")).to be(true)
        expect(overview.chain_refusal_said?("Nothing was written: the shop could not be read (a request failed). #{read}")).to be(false)
        expect(overview.chain_refusal_said?("… #{Shopify::PushAndActivate::STOCK_NEXT}")).to be(false)

        push
        expect(overview.chain.refusal).to be_nil
        expect(overview.chain_refusal_said?(nil)).to be(false)

        prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: by)
        push(action: "activate", shopify_product_id: "gid://shopify/Product/7001", product_status: "ACTIVE")
        expect(overview.chain.refusal).to eq(Shopify::PushAndActivate::ACTIVE)
        expect(overview.chain_refusal_said?(nil)).to be(false)
      end
    end
  end

  describe "what the last \"Push & activate\" came to" do
    it "is said while the row it ended with is the product's latest push, and no longer after another" do
      basis = push(started_by: Imports::Automation::BY)
      request = clicked(basis)
      request.claim!
      ended = push(problems: [ { "code" => "new_one", "detail" => "…", "blocks" => false } ])
      request.finish!(ended)

      sentence, row = overview.chain_outcome
      expect(sentence).to start_with("Nothing was written: reading the shop again noted something the page had not shown (new_one).")
      expect(row).to eq(ended)

      push
      expect(overview.chain_outcome).to be_nil
    end

    it "is not said of a request that ended without a row, of one under way, or of a write of one kind" do
      basis = push
      request = clicked(basis)
      expect(overview.chain_outcome).to be_nil

      request.claim!
      request.finish!(nil)
      expect(overview.chain_outcome).to be_nil

      other = push
      plain = prepared.shop_push_requests.create!(dry_run: false, confirms: other, shop_domain: ShopifyHelpers::SHOP, requested_by: by, created_at: Time.current)
      plain.claim!
      plain.finish!(push(dry_run: false, status: "done"))
      expect(overview.chain_outcome).to be_nil
    end
  end

  describe "what stands in the way" do
    let(:blocker) { { "code" => "title_in_shop", "detail" => "…", "blocks" => true } }

    it "is the latest push's, while that push still shows the product as it is" do
      push(status: "blocked", problems: [ blocker ])
      expect(overview.in_the_way).to eq([ blocker ])

      # A push that broke before it had a plan names no digest: what it says stands.
      push(status: "blocked", problems: [ blocker ], plan_digest: nil)
      expect(overview.in_the_way).to eq([ blocker ])
    end

    it "is nothing once a decision was made after that push, or the plan is another: the page does not send a person after what may be settled" do
      push(status: "blocked", problems: [ blocker ], plan_digest: "another plan")
      expect(overview.in_the_way).to be_empty

      latest = push(status: "blocked", problems: [ blocker ])
      expect(overview.in_the_way).to eq([ blocker ])
      prepared.decisions.create!(action: "flag", decided_by: by, details: {}, created_at: latest.created_at)
      expect(overview.in_the_way).to be_empty
    end
  end
end
