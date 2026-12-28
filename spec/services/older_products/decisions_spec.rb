require "rails_helper"

# The one writer of a person's words about the shop's older products (#51):
# what it takes, what it leaves alone, and that nothing else writes the two
# tables. Made-up titles.
RSpec.describe OlderProducts::Decisions do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 24, 10) }
  let(:walks) { catalogue_walks(supplier) }
  let(:mira) { older_product(1, "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio") }
  let(:tavi) { older_product(2, "Made-up Saga - Tavi | by Nimbus Studio") }
  let(:orrin) { older_product(3, "Made-up Saga - Orrin | by Nimbus Studio") }
  let!(:deluxe) { catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", id: 101, walk: walks.last) }
  let!(:beach) { catalogue_card("【PRE-ORDER】Nimbus Studio Beach Mira", id: 102, walk: walks.last) }
  let!(:tavi_card) { catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Tavi", id: 103, walk: walks.last) }
  let(:products) { [ mira, tavi, orrin ] }
  # The cards beside Mira, as a decision keeps them.
  let(:beside) { [ { "id" => "101", "title" => "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe" }, { "id" => "102", "title" => "【PRE-ORDER】Nimbus Studio Beach Mira" } ] }

  around { |example| travel_to(now) { example.run } }

  def classes = OlderProducts::Classes.new(products, catalogue: OlderProducts::Catalogue.new(supplier))
  def signatures = classes.verdicts.transform_values(&:signature)
  # The choices as a Hash, or written out: a product's ID before its word.
  def save(choices = {}, by: "anna@example.com", seen: signatures, **more) = described_class.new(by: by).save_products(choices.merge(more), seen: seen) { classes }
  def klass(product) = classes[product.id].then { |verdict| [ verdict.klass, verdict.reason ] }

  describe "#save_products" do
    it "writes one row per choice, with who, the product as it was shown and the cards beside it" do
      result = save(mira.id => "card:101", orrin.id => "left_out")

      expect([ result.saved.size, result.changed, result.refused, result.any? ]).to eq([ 2, [], [], true ])
      expect(OlderProductDecision.order(:id).map { |row| row.attributes.except("id") }).to eq(
        [
          { "shopify_product_id" => mira.id, "kind" => "card", "product_title" => mira.title, "vendor" => "Nimbus Studio", "supplier_id" => supplier.id, "card_external_id" => "101",
            "card_title" => "【PRE-ORDER】Nimbus Studio 1:6 Mira Deluxe", "candidates" => beside, "decided_by" => "anna@example.com", "created_at" => now },
          { "shopify_product_id" => orrin.id, "kind" => "left_out", "product_title" => orrin.title, "vendor" => "Nimbus Studio", "supplier_id" => nil, "card_external_id" => nil,
            "card_title" => nil, "candidates" => [], "decided_by" => "anna@example.com", "created_at" => now }
        ]
      )
      expect([ klass(mira), klass(tavi), klass(orrin) ]).to eq([ %w[still_listed decided], %w[still_listed one_card], %w[left_out left_out] ])
    end

    it "takes “none” for a product that is not clear, with the cards the person saw" do
      save(mira.id => "none")

      expect(OlderProductDecision.sole).to have_attributes(kind: "none", candidates: beside, card_external_id: nil, supplier_id: nil)
      expect(klass(mira)).to eq(%w[no_longer_listed decided])
    end

    it "leaves a row alone whose product is no longer what the page showed, and saves the others" do
      seen = signatures
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0", id: 104, walk: walks.last)

      result = save({ mira.id => "none", orrin.id => "left_out" }, seen: seen)

      expect([ result.saved.map(&:shopify_product_id), result.changed, result.refused ]).to eq([ [ orrin.id ], [ mira.id ], [] ])
      expect(klass(mira)).to eq(%w[not_clear near_cards])
    end

    it "leaves a row alone where somebody else decided meanwhile, where the page gave no signature, and where the product is not compared" do
      seen = signatures
      save(mira.id => "left_out")

      result = save({ mira.id => "none", tavi.id => "left_out", "gid://shopify/Product/99" => "left_out", orrin.id => "left_out" }, seen: seen.except(tavi.id), by: "ben@example.com")

      expect([ result.changed, result.saved.map(&:shopify_product_id), result.any? ]).to eq([ [ mira.id, tavi.id, "gid://shopify/Product/99" ], [ orrin.id ], true ])
      expect(OlderProductDecision.where(shopify_product_id: mira.id).pluck(:kind, :decided_by)).to eq([ [ "left_out", "anna@example.com" ] ])
    end

    it "refuses a card that is not beside the product, a card for a product that is not “not clear”, and any other word" do
      result = save(mira.id => "card:103", tavi.id => "card:103", orrin.id => "card:101")
      odd = save(mira.id => "card:101x", tavi.id => "still_listed", orrin.id => "")

      expect([ result.saved, result.refused, result.any? ]).to eq([ [], [ mira.id, tavi.id, orrin.id ], false ])
      expect([ odd.saved, odd.refused ]).to eq([ [], [ mira.id, tavi.id, orrin.id ] ])
      expect(OlderProductDecision.count).to eq(0)
    end

    it "refuses a card that belongs to another product: one a person chose it for, or one the import linked its listing to" do
      other = older_product(4, "Made-up Saga - Mira | Night | by Nimbus Studio")
      products << other
      save(other.id => "card:101")

      expect(save(mira.id => "card:101").refused).to eq([ mira.id ])
      expect(save(mira.id => "card:102").saved.size).to eq(1)

      stocked_product(listing: { supplier: supplier, external_id: "103" })
      products << older_product(5, "Made-up Saga - Tavi 2.0 | by Nimbus Studio")
      expect(save("gid://shopify/Product/5" => "card:103").refused).to eq([ "gid://shopify/Product/5" ])
    end

    it "saves neither of two products one card was chosen for in one save, names them, and saves the others" do
      night = older_product(4, "Made-up Saga - Mira | Night | by Nimbus Studio")
      dawn = older_product(5, "Made-up Saga - Mira | Dawn | by Nimbus Studio")
      products.push(night, dawn)
      result = save(mira.id => "card:101", night.id => "card:101", dawn.id => "card:102", orrin.id => "left_out", tavi.id => "left_out")

      expect(result).to have_attributes(changed: [], refused: [], twice: { mira.id => mira.title, night.id => night.title }, any?: true)
      expect(OlderProductDecision.order(:id).pluck(:shopify_product_id, :kind)).to eq([ [ dawn.id, "card" ], [ orrin.id, "left_out" ], [ tavi.id, "left_out" ] ])
      expect([ klass(mira), klass(night) ]).to eq([ %w[not_clear near_cards], %w[not_clear near_cards] ])
    end

    it "saves the one of two whose row is still what the page showed: the other's choice is none" do
      night = older_product(4, "Made-up Saga - Mira | Night | by Nimbus Studio")
      products.push(night)
      result = save({ mira.id => "card:101", night.id => "card:101" }, seen: signatures.merge(night.id => "another"))

      expect([ result.saved.map(&:shopify_product_id), result.changed, result.twice ]).to eq([ [ mira.id ], [ night.id ], {} ])
    end

    it "takes “none” only for a product that is not clear, and only on a basis" do
      expect(save(tavi.id => "none", orrin.id => "none").refused).to eq([ tavi.id, orrin.id ])

      walks.last.update_columns(cards_not_kept: 1)
      expect(klass(mira)).to eq(%w[not_clear no_basis])
      expect(save(mira.id => "none", tavi.id => "card:103").refused).to eq([ mira.id, tavi.id ])
      expect(OlderProductDecision.count).to eq(0)
    end

    it "takes “left out” for a product of any class but a vendor's and one that is left out, also without a basis" do
      walks.last.update_columns(cards_not_kept: 1)
      expect(save(mira.id => "left_out").saved.size).to eq(1)
      expect(save(mira.id => "left_out").refused).to eq([ mira.id ])

      VendorDecision.create!(vendor: "Nimbus Studio", not_suppliers: true, decided_by: "anna@example.com")
      expect(save(tavi.id => "left_out", orrin.id => "take_back").refused).to eq([ tavi.id, orrin.id ])
    end

    it "takes “left out” for a product that is still listed" do
      expect(klass(tavi)).to eq(%w[still_listed one_card])
      save(tavi.id => "left_out")

      expect(klass(tavi)).to eq(%w[left_out left_out])
    end

    it "takes a word back only where there is one, and the code compares again" do
      expect(save(mira.id => "take_back").refused).to eq([ mira.id ])

      save(mira.id => "none")
      save(orrin.id => "left_out")
      result = save(mira.id => "take_back", orrin.id => "take_back")

      expect(result.saved.map(&:kind)).to eq(%w[taken_back taken_back])
      expect([ klass(mira), klass(orrin) ]).to eq([ %w[not_clear near_cards], %w[no_longer_listed no_card] ])
      expect(OlderProductDecision.where(shopify_product_id: mira.id).pluck(:kind)).to eq(%w[none taken_back])
    end

    it "takes back a word that no longer counts as well" do
      save(mira.id => "card:101")
      deluxe.update!(last_seen_at: walks.first.started_at - 1.hour)
      expect(klass(mira)).to eq(%w[not_clear card_gone])

      expect(save(mira.id => "take_back").saved.map(&:kind)).to eq(%w[taken_back])
      expect(klass(mira)).to eq(%w[not_clear near_cards])
    end

    it "saves nothing where one row cannot be written: all of a save or none of it" do
      allow(OlderProductDecision).to receive(:create!).and_wrap_original do |create, row|
        raise ActiveRecord::RecordInvalid if row[:shopify_product_id] == orrin.id

        create.call(row)
      end

      expect { save(mira.id => "none", orrin.id => "left_out") }.to raise_error(ActiveRecord::RecordInvalid)
      expect(OlderProductDecision.count).to eq(0)
    end

    it "works the classes out under its lock, once, and after the lock is taken" do
      order = []
      allow(ApplicationRecord.connection).to receive(:execute).and_wrap_original do |execute, sql, *rest|
        order << :lock if sql.include?("pg_advisory_xact_lock(48219, 1)")
        execute.call(sql, *rest)
      end

      described_class.new(by: "anna@example.com").save_products({ orrin.id => "left_out" }, seen: signatures) do
        order << :classes
        classes
      end

      expect(order).to eq(%i[lock classes])
    end

    it "needs to know who decides" do
      expect { described_class.new(by: " ") }.to raise_error(ArgumentError, "Say who decides.")
    end
  end

  describe "#save_vendors" do
    def save_vendors(words = {}, known: [ "Nimbus Studio", "Other Works", "" ], by: "anna@example.com", **more) = described_class.new(by: by).save_vendors(words.merge(more), known: known)

    it "writes a row for a vendor whose word changes, and none for one that stays as it is" do
      rows = save_vendors("Nimbus Studio" => false, "Other Works" => true, "" => true)

      expect(rows.map { |row| [ row.vendor, row.not_suppliers, row.decided_by, row.created_at ] }).to eq([ [ "Other Works", true, "anna@example.com", now ], [ "", true, "anna@example.com", now ] ])
      expect(save_vendors("Nimbus Studio" => false, "Other Works" => true, "" => true)).to eq([])
      expect(VendorDecision.count).to eq(2)
    end

    it "adds a row where a tick is removed, and keeps the rows before it" do
      save_vendors("Other Works" => true)
      travel 1.hour
      rows = save_vendors({ "Other Works" => false }, by: "ben@example.com")

      expect(rows.map { |row| [ row.vendor, row.not_suppliers, row.decided_by ] }).to eq([ [ "Other Works", false, "ben@example.com" ] ])
      expect(VendorDecision.order(:id).pluck(:not_suppliers, :decided_by)).to eq([ [ true, "anna@example.com" ], [ false, "ben@example.com" ] ])
      expect(VendorDecision.current.transform_values(&:not_suppliers)).to eq("Other Works" => false)
    end

    it "takes a word only for a vendor the page may decide about, and only yes or no" do
      expect(save_vendors({ "Unheard Of" => true, "Other Works" => "1", "Nimbus Studio" => nil })).to eq([])
      expect(VendorDecision.count).to eq(0)
    end
  end

  describe "who writes the two tables" do
    def sources
      %w[app lib config db/seeds.rb].flat_map { |root| File.file?(Rails.root.join(root)) ? [ Rails.root.join(root) ] : Rails.root.glob("#{root}/**/*.{rb,erb,rake}") }
                                    .to_h { |file| [ file.relative_path_from(Rails.root).to_s, file.read ] }
    end

    def code(text) = text.lines.reject { |line| line.strip.start_with?("#") }.join

    it "is this class alone: nothing else creates, changes or removes a word" do
      writes = /(?:VendorDecision|OlderProductDecision)\s*\.\s*(?:create|new|insert|upsert|update|delete|destroy|import|find_or|first_or|where\([^)]*\)\.(?:update|delete|destroy))|(?:vendor_decisions|older_product_decisions)\b.*\b(?:INSERT|UPDATE|DELETE)\b|\b(?:INSERT INTO|UPDATE|DELETE FROM)\s+(?:vendor_decisions|older_product_decisions)/i

      expect(sources.select { |_, text| code(text).match?(writes) }.keys).to eq([ "app/services/older_products/decisions.rb" ])
    end

    it "has two callers, the two actions of the page, and each writes nothing else and starts nothing" do
      # The stock file names the lock alone: no decision is written while a file is made.
      callers = sources.select { |_, text| code(text).gsub("OlderProducts::Decisions::LOCK", "").include?("OlderProducts::Decisions") }.keys

      expect(callers).to eq(%w[app/controllers/admin/inventory_decisions_controller.rb app/controllers/admin/inventory_vendors_controller.rb])
      (%w[app/services/older_products/decisions.rb app/services/older_products/classes.rb app/services/older_products/catalogue.rb app/services/older_products/fit.rb] +
        %w[app/controllers/admin/inventory_decisions_controller.rb app/controllers/admin/inventory_vendors_controller.rb app/helpers/admin/older_products_helper.rb]).each do |path|
        expect(code(sources.fetch(path))).not_to match(/perform_later|perform_now|Http::|Shopify::Client|Seal::|Ai::|allow_mutations|Mutations|Imports::Decisions|ShopVariant|StockEntry|Purchase\b|Push\b|\.update!|\.update_all|\.delete|\.destroy/), path
      end
    end
  end

  it "writes the two tables of a person's words and no other" do
    tables = -> { ApplicationRecord.connection.tables.sort.without("schema_migrations", "ar_internal_metadata", "vendor_decisions", "older_product_decisions").to_h { |table| [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{table} ORDER BY 1").to_a ] } }
    before = tables.call

    save(mira.id => "card:101", orrin.id => "left_out")
    described_class.new(by: "anna@example.com").save_vendors({ "Nimbus Studio" => true }, known: [ "Nimbus Studio" ])

    expect([ OlderProductDecision.count, VendorDecision.count ]).to eq([ 2, 1 ])
    expect(tables.call).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
  end
end
