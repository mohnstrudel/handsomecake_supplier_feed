require "rails_helper"

RSpec.describe Shopify::PushReport do
  let(:prepared) { instance_double(PreparedProduct, id: 5, supplier_product: nil) }

  def push(**attributes)
    ShopPush.new(action: "complete", dry_run: true, status: "planned", shopify_product_id: "gid://shopify/Product/7001", steps: [], problems: [], **attributes)
  end

  it "says that a product lacks nothing when a dry run found no step to take" do
    expect(described_class.text(push, prepared)).to eq("Prepared product 5: DRY RUN, nothing was sent: the shop's product lacks nothing (complete gid://shopify/Product/7001)")
  end

  # Owner, 2026-12-11: a run reads the shop's references first where they
  # are too old for a plan. That reading is no step a run takes in the shop.
  describe "a reading of the shop's references" do
    let(:read) do
      { "name" => "references", "status" => "ok", "operation" => "shop: references", "about" => {
        "outcome" => "read", "read_at" => "2026-12-11T09:00:00Z", "before" => "2026-12-10T03:00:00Z",
        "counts" => { "location" => 1, "entry: franchise" => 3, "entry: scale" => 2, "locale" => 4 }
      } }
    end
    let(:failed) do
      { "name" => "references", "status" => "skipped", "operation" => "shop: references", "about" => { "outcome" => "failed", "before" => "2026-12-10T03:00:00Z" },
        "errors" => [ { "message" => "Reading them just now failed: Shopify rejected the access token (HTTP 401) (Shopify::AuthenticationError)." } ] }
    end

    it "is a line, and a dry run that has no other step lacks nothing" do
      expect(described_class.text(push(steps: [ read ]), prepared)).to eq(<<~TEXT.chomp)
        Prepared product 5: DRY RUN, nothing was sent: the shop's product lacks nothing (complete gid://shopify/Product/7001)
          ok       references      shop: references: read again at 2026-12-11T09:00:00Z, 10 rows (entry 5, locale 4, location 1); the reading before: 2026-12-10T03:00:00Z
      TEXT
    end

    it "says what became of a reading that did not go through" do
      expect(described_class.text(push(status: "blocked", steps: [ failed ]), prepared)).to eq(<<~TEXT.chomp)
        Prepared product 5: NOT sent: something stands in the way (complete gid://shopify/Product/7001)
          skipped  references      shop: references: not read again (failed); the reading before: 2026-12-10T03:00:00Z
                   Reading them just now failed: Shopify rejected the access token (HTTP 401) (Shopify::AuthenticationError).
      TEXT
    end

    it "does not turn a run that sent nothing into one that wrote" do
      expect(described_class.verdict(push(action: "activate", dry_run: false, status: "done", steps: [ read ]))).to eq(described_class::WAS_ACTIVE)
      expect(described_class.verdict(push(action: "activate", status: "planned", steps: [ read ]))).to eq(described_class::NOTHING_TO_ACTIVATE)
      expect(described_class.verdict(push(action: "maintain", status: "planned", steps: [ read ]))).to eq(described_class::NOTHING_TO_MAINTAIN)
      expect(described_class.verdict(push(action: "maintain", dry_run: false, status: "done", steps: [ read ]))).to eq(described_class::MAINTENANCE.fetch("nothing"))
    end
  end

  # Owner, 2026-12-11 (#58): a person sees in a dry run what a new product is filed as.
  describe "the creating call" do
    def creating(input, about: nil)
      { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct", "about" => about,
        "variables" => { "input" => { "title" => "Messmer", "status" => "DRAFT", "variants" => [], "metafields" => [] }.merge(input) } }.compact
    end

    it "says the product type and Shopify's standard category by its full name" do
      step = creating({ "productType" => "Collectibles > Video Games > Figurines", "category" => "gid://shopify/TaxonomyCategory/ae-2-2" },
                      about: { "category" => "Arts & Entertainment > Hobbies & Creative Arts > Collectibles" })

      expect(described_class.summary(step)).to eq(
        "\"Messmer\" as DRAFT; ; 0 metafields; type Collectibles > Video Games > Figurines, category Arts & Entertainment > Hobbies & Creative Arts > Collectibles"
      )
    end

    it "names the category by its ID where the step recorded no name, and says where there is none" do
      expect(described_class.filed_as(creating({ "category" => "gid://shopify/TaxonomyCategory/ae-2-2" }))).to eq("type (none), category gid://shopify/TaxonomyCategory/ae-2-2")
      expect(described_class.filed_as(creating({ "productType" => "Collectibles > Figurines" }))).to eq("type Collectibles > Figurines, category (none)")
    end
  end

  it "lists the steps of a dry run that found something to add" do
    steps = [ { "name" => "metafields", "status" => "planned", "operation" => "SetMetafields", "variables" => { "metafields" => [ { "key" => "edition" } ] } } ]

    expect(described_class.text(push(steps: steps), prepared)).to eq(<<~TEXT.chomp)
      Prepared product 5: DRY RUN, nothing was sent (complete gid://shopify/Product/7001)
        planned  metafields      SetMetafields: edition
    TEXT
  end
end
