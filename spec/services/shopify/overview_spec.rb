require "rails_helper"

# What the section "Shop" reads of "Push & activate" (#97), from the
# database alone: when the button is offered, what the page is told to do
# first, what the last one came to, and whether a push still shows the
# product as it is. The rows are the ones Shopify::Push leaves, against the
# stand-in shop (spec/support/writable_shop.rb): a row made by hand has
# what its example thought of, and not what a run records.
RSpec.describe Shopify::Overview do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:by) { "anna@example.com" }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:released) { configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") }
  let(:chain) { Shopify::PushAndActivate }

  attr_reader :shop, :seal, :prepared

  around { |example| with_env(configured) { example.run } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    @prepared = prepare(supplier_listing(**attributes)).prepared
    @shop = WritableShop.new(self)
    @seal = seal_with
    Shopify::ReferenceSync.call(client: shopify_client)
  end

  def overview = described_class.new(prepared.reload)
  def dry_run(by: self.by, **kind) = Shopify::Push.new(by: by, client: shopify_client, seal: Seal::Client.new(token: SealHelpers::SEAL_TOKEN), **kind).call(prepared.reload)
  def write(**kind) = Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: seal, write: true, **kind).call(prepared.reload)
  # Something in the way: the shop has a product with the plan's title.
  def blocked
    shop.products[ShopifyHelpers::SHOP_PRODUCT_ID] = shop_product(title: prepared.title)
    dry_run
  ensure
    shop.products.delete(ShopifyHelpers::SHOP_PRODUCT_ID)
  end

  # The click, as the POST makes it, and the chain as the job runs it.
  def clicked(basis = chain.offer(prepared.reload).basis, **attributes)
    prepared.shop_push_requests.create!({ dry_run: false, combined: true, confirms: basis, plan_digest: basis.plan_digest, shop_domain: ShopifyHelpers::SHOP, requested_by: by,
                                          created_at: Time.current }.merge(attributes))
  end

  def run(request)
    request.claim!
    last = chain.new(request, client: shopify_client(allow_mutations: true), seal: seal, write: true, may_write: -> { }, reader: shopify_client,
                              seal_reader: Seal::Client.new(token: SealHelpers::SEAL_TOKEN), sleeper: ->(_) { }).call
    request.finish!(last)
    last
  end

  describe "the button" do
    it "is offered where pushes from the pages are released, the shop is configured and no request waits" do
      dry_run

      with_env(released) { expect(overview.chain_offered?).to be(true) }
      with_env(configured) { expect(overview.chain_offered?).to be(false) }
      with_env(released.merge("SHOPIFY_ADMIN_TOKEN" => nil)) { expect(overview.chain_offered?).to be(false) }

      with_env(released) do
        prepared.shop_push_requests.create!(dry_run: true, requested_by: by, created_at: Time.current)
        expect(overview.chain_offered?).to be(false)
      end
    end

    it "is not offered where the offer refuses, and the page is told which dry run comes first: only where it can be asked for" do
      dry_run
      shop.respond("CreateProduct", status: 502, body: "")
      expect(write).to have_attributes(status: "failed")

      with_env(released) do
        expect(overview).to have_attributes(chain_offered?: false, chain_in_doubt?: true, chain_next: :read)
      end
      # Without the release the page offers no "Push & activate", and says nothing of a doubt about it.
      with_env(configured) { expect(overview).to have_attributes(chain_in_doubt?: false, chain_next: nil) }
      with_env(released.merge("SHOPIFY_ADMIN_TOKEN" => nil)) { expect(overview.chain_next).to be_nil }
    end

    it "is told to read the stock, or to check the draft, where the refusal ends in that dry run" do
      with_env(released) do
        dry_run
        shop.lose_stock!
        expect(run(clicked)).to have_attributes(dry_run: false, status: "incomplete")
        expect(overview).to have_attributes(chain_offered?: false, chain_in_doubt?: false, chain_next: :stock)

        # The number the import put there, stated by the shop: the stock is in place, and the price the draft has is not the plan's.
        variant = prepared.shop_variants.sole
        variant.update_columns(shop_available: variant.offered, shop_available_at: Time.current, shop_read_at: Time.current, shop_read_via: "reading")
        shop.stock!(variant.sku, variant.offered)
        shop.product["variants"]["nodes"].first["price"] = "1.00"
        expect(dry_run(activate: true).problems.map { |problem| problem["code"] }).to include("draft_differs")
        expect(overview).to have_attributes(chain_offered?: false, chain_next: :check)
      end
    end
  end

  describe "why the button is not offered" do
    it "is said where no sentence of a last run stands, or where that sentence neither sends to a dry run nor ends in the reason; never for an active product" do
      with_env(released) do
        blocked
        expect(overview.chain.refusal).to eq(chain::IN_THE_WAY)
        expect(overview.chain_refusal_said?(nil)).to be(true)
        expect(overview.chain_refusal_said?("The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute.")).to be(true)
        # A sentence that sends to a dry run of the page, or that ends in the refusal itself, has said it.
        expect(overview.chain_refusal_said?("Nothing was written: the shop could not be read (a request that only reads failed), and nothing was sent. #{chain::READ}")).to be(false)
        expect(overview.chain_refusal_said?("… #{chain::STOCK_READ}")).to be(false)
        expect(overview.chain_refusal_said?("Once that is settled, #{chain::CHECK}")).to be(false)
        expect(overview.chain_refusal_said?("The draft was not activated. #{chain::IN_THE_WAY}")).to be(false)

        dry_run
        expect(overview.chain.refusal).to be_nil
        expect(overview.chain_refusal_said?(nil)).to be(false)

        expect(run(clicked)).to have_attributes(action: "activate", status: "done")
        expect(overview.chain.refusal).to eq(chain::ACTIVE)
        expect(overview.chain_refusal_said?(nil)).to be(false)
      end
    end
  end

  describe "what the last \"Push & activate\" came to" do
    it "is said while the row it ended with is the product's latest push, and no longer after another" do
      basis = dry_run(by: Imports::Automation::BY)
      request = clicked(basis)
      shop.scopes.delete("write_publications")
      ended = run(request)

      sentence, row = overview.chain_outcome
      expect(sentence).to start_with("Nothing was written: reading the shop again noted something the page had not shown (The app lacks a permission).")
      # It ends in why the button is not offered by now, so that the page says that once.
      expect(sentence).to end_with(overview.chain.refusal)
      expect(row).to eq(ended)

      dry_run
      expect(overview.chain_outcome).to be_nil
    end

    it "is not said of a request that ended without a row, of one under way, or of a write of one kind" do
      basis = dry_run
      request = clicked(basis)
      expect(overview.chain_outcome).to be_nil

      request.claim!
      request.finish!(nil)
      expect(overview.chain_outcome).to be_nil

      other = dry_run
      plain = prepared.shop_push_requests.create!(dry_run: false, confirms: other, shop_domain: ShopifyHelpers::SHOP, requested_by: by, created_at: Time.current)
      plain.claim!
      plain.finish!(write)
      expect(prepared.shop_pushes.order(:id).last).to have_attributes(dry_run: false, status: "done")
      expect(overview.chain_outcome).to be_nil
    end
  end

  describe "what stands in the way" do
    it "is the latest push's, while that push still shows the product as it is" do
      latest = blocked
      expect(latest.blockers.map { |blocker| blocker["code"] }).to eq(%w[title_in_shop])
      expect(overview.in_the_way).to eq(latest.blockers)

      # A push that was stopped before it had a plan names no digest: what it says stands.
      stopped = ShopPush.refused!(prepared, by: by, dry_run: true, code: "product_busy", detail: "Nothing was read.")
      expect(stopped.plan_digest).to be_nil
      expect(overview.in_the_way).to eq(stopped.blockers)
    end

    it "is nothing once a decision was made after that push, or the plan is another: the page does not send a person after what may be settled" do
      latest = blocked
      expect(overview.in_the_way).to eq(latest.blockers)
      prepared.decisions.create!(action: "flag", decided_by: by, details: {}, created_at: latest.created_at)
      expect(overview.in_the_way).to be_empty

      travel(1.second) do
        again = blocked
        expect(overview.in_the_way).to eq(again.blockers)
        # The location of the stock gets another name: another plan than the push was made of.
        ShopReference.where(kind: "location").update_all(name: "Another Warehouse")
        expect(overview.in_the_way).to be_empty
      end
    end
  end
end
