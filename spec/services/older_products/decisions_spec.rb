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

    it "takes “none” for a product the code found by its picture or the model did, never for one its titles give a listing" do
      shop_picture(2, 1, seed: 1)
      expect(save(tavi.id => "none").refused).to eq([ tavi.id ])
      # A theme on the listing: the titles alone do not settle it.
      tavi_card.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Harbour Tavi", thumbnail_url: card_picture_url(103))
      card_picture(tavi_card, seed: 1)
      expect(klass(tavi)).to eq(%w[still_listed same_picture])
      # A listing of a studio written alike, which is not near and may be the product's: the page shows it too, since the word covers it.
      catalogue_card("【PRE-ORDER】Nimbuss Studio Tavi", id: 105, walk: walks.last)
      expect(klass(tavi)).to eq(%w[still_listed same_picture])
      expect(classes[tavi.id].beside.map(&:external_id)).to eq(%w[105])
      # Taken in for its stock with it: a person confirmed the listing.
      linked = OlderProducts::Classes.new(products, catalogue: OlderProducts::Catalogue.new(supplier), linked: { "103" => tavi.id })
      expect([ linked[tavi.id].reason, linked[tavi.id].none_offered? ]).to eq([ "same_picture", false ])
      expect(save(tavi.id => "none").refused).to be_empty
      expect(OlderProductDecision.sole.candidates.map { |card| card["id"] }).to match_array(%w[103 105])
      expect(klass(tavi)).to eq(%w[no_longer_listed decided])
      save(tavi.id => "take_back")
      expect(klass(tavi)).to eq(%w[still_listed same_picture])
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

    # The shop's pictures are read for hours, slice by slice (#165).
    it "waits for no slice of the shop's pictures" do
      other_session do |connection|
        connection.exec("SELECT pg_advisory_lock(#{ShopPicturesJob::Lock::NAMESPACE}, 1)")
        ApplicationRecord.transaction do
          ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '500ms'")
          expect(save(orrin.id => "left_out").saved.size).to eq(1)
        end
      end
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
    let(:vale) { older_product(4, "Made-up Saga - Vale | by Other Works", vendor: "Other Works") }
    let(:kal) { older_product(5, "Made-up Saga - Kal | by Other Works", vendor: "Other Works") }
    let(:products) { [ mira, tavi, orrin, vale, kal ] }
    let(:units) { { vale.id => 3 } }

    # The vendors as the page works them out.
    def vendors
      found = classes
      said = VendorDecision.current
      found.verdicts.values.group_by { |verdict| verdict.product.vendor }.to_h { |name, verdicts| [ name, OlderProducts::Vendor.new(name, verdicts: verdicts, units: units, classes: found, decision: said[name]) ] }
    end
    def shown = vendors.transform_values(&:signature)
    def say(words, by: "anna@example.com", seen: shown) = described_class.new(by: by).save_vendors(words, seen: seen) { vendors }
    def rows = VendorDecision.order(:id).pluck(:vendor, :word, :known_as, :decided_by)

    it "writes one row for each vendor something is said of, with who and when" do
      result = say({ "Other Works" => "not_suppliers", "Nimbus Studio" => "not_suppliers" })

      expect(result.saved.map { |row| [ row.vendor, row.word, row.not_suppliers, row.decided_by, row.created_at ] })
        .to eq([ [ "Other Works", "not_suppliers", true, "anna@example.com", now ], [ "Nimbus Studio", "not_suppliers", true, "anna@example.com", now ] ])
      expect([ result.changed, result.refused ]).to eq([ [], [] ])
      expect(say({ "Other Works" => "not_suppliers" })).to have_attributes(saved: [], refused: [ "Other Works" ])
      expect(classes.counts).to include("not_suppliers" => 5)
    end

    it "keeps with “nothing of this studio” the products it was said of, and refuses it for a vendor it touches nothing of" do
      expect(say({ "Nimbus Studio" => "nothing_listed" })).to have_attributes(saved: [], changed: [], refused: [ "Nimbus Studio" ])

      row = say({ "Other Works" => "nothing_listed" }).saved.sole
      expect(row.products).to eq([ { "id" => vale.id, "title" => vale.title }, { "id" => kal.id, "title" => kal.title } ])
      expect([ klass(vale), klass(kal) ]).to eq([ %w[no_longer_listed nothing_listed] ] * 2)
      expect(say({ "Other Works" => "nothing_listed" }).refused).to eq([ "Other Works" ])
    end

    it "takes “nothing of this studio” again once a product came to it, for that one and those before" do
      say({ "Other Works" => "nothing_listed" })
      products << older_product(6, "Made-up Saga - Rook | by Other Works", vendor: "Other Works")
      expect(classes["gid://shopify/Product/6"].reason).to eq("studio_unknown")

      expect(say({ "Other Works" => "nothing_listed" }).saved.sole.products.pluck("id")).to contain_exactly(vale.id, kal.id, "gid://shopify/Product/6")
      expect(classes.ids("no_longer_listed")).to include(vale.id, kal.id, "gid://shopify/Product/6")
    end

    it "leaves a product out of it that a listing stands beside, of a studio the vendor was once said to be" do
      say({ "Other Works" => "studio:Nimbus Studio" })
      catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 Vale", id: 201, walk: walks.last)
      travel 1.hour
      say({ "Other Works" => "taken_back" })

      expect(klass(vale)).to eq(%w[not_clear studio_unknown])
      expect(say({ "Other Works" => "nothing_listed" }).saved.sole.products.pluck("id")).to eq([ kal.id ])
      expect(klass(vale)).to eq(%w[not_clear studio_unknown])
    end

    it "leaves the products out of it that a person decided about" do
      save(vale.id => "left_out")

      expect(say({ "Other Works" => "nothing_listed" }).saved.sole.products.pluck("id")).to eq([ kal.id ])
      expect(klass(vale)).to eq(%w[left_out left_out])
    end

    it "keeps a studio as the catalogue writes it, and refuses one the catalogue does not know, the vendor's own, and the one that stands" do
      expect(say({ "Other Works" => "studio:NIMBUS toys" }).saved.sole).to have_attributes(word: "known_as", known_as: "Nimbus Studio")
      expect(say({ "Other Works" => "studio:Nimbus Studio" }).refused).to eq([ "Other Works" ])
      [ "Nimbus Studio", "Unheard Of", "Studio", "Nimbus Studio 1:6 Tavi", "", " " ].each { |text| expect(say({ "Nimbus Studio" => "studio:#{text}" }).refused).to eq([ "Nimbus Studio" ]), text }
      expect(rows.size).to eq(1)
    end

    it "takes a word back only where one stands, and one word follows another without that" do
      expect(say({ "Other Works" => "taken_back" }).refused).to eq([ "Other Works" ])
      say({ "Other Works" => "nothing_listed" })
      travel 1.hour
      say({ "Other Works" => "studio:Nimbus Studio" }, by: "ben@example.com")
      say({ "Other Works" => "taken_back" })

      expect(rows).to eq([ [ "Other Works", "nothing_listed", nil, "anna@example.com" ], [ "Other Works", "known_as", "Nimbus Studio", "ben@example.com" ], [ "Other Works", "taken_back", nil, "anna@example.com" ] ])
      expect(say({ "Other Works" => "taken_back" }).refused).to eq([ "Other Works" ])
      expect(klass(vale)).to eq(%w[not_clear studio_unknown])
    end

    it "leaves a vendor alone that is not what the page showed: its units, its products, its class, the word that stands, the studios offered, or no signature" do
      earlier = shown
      expect(say({ "Other Works" => "not_suppliers", "Unheard Of" => "not_suppliers" }, seen: {})).to have_attributes(saved: [], changed: [ "Other Works", "Unheard Of" ])
      {
        "units" => -> { units[kal.id] = 1 }, "a product less" => -> { products.delete(kal) }, "a title" => -> { products[3] = vale.with(title: "Made-up Saga - Vale 2.0 | by Other Works") },
        "a class" => -> { catalogue_card("【PRE-ORDER】Other Works Vale", id: 201, walk: walks.last) }, "a studio offered" => -> { catalogue_card("【PRE-ORDER】Other Work Studio 1:6 Rook", id: 202, walk: walks.last) },
        "a word" => -> { VendorDecision.create!(vendor: "Other Works", word: "taken_back", decided_by: "ben@example.com") }
      }.each do |what, change|
        held = [ products.dup, units.dup ]
        VendorDecision.transaction do
          change.call
          expect(say({ "Other Works" => "nothing_listed" }, seen: earlier)).to have_attributes(saved: [], changed: [ "Other Works" ]), what
          raise ActiveRecord::Rollback
        end
        products.replace(held.first)
        units.replace(held.last)
      end
      expect(say({ "Other Works" => "nothing_listed" }, seen: earlier).saved.size).to eq(1)
    end

    it "works the vendors out again under the lock, never before it" do
      order = []
      seen = shown
      allow(described_class).to receive(:lock!).and_wrap_original { |lock| order << :lock && lock.call }
      described_class.new(by: "anna@example.com").save_vendors({ "Other Works" => "not_suppliers" }, seen: seen) { order << :vendors && vendors }

      expect(order).to eq(%i[lock vendors])
    end

    it "takes no other word" do
      [ "known_as", "studio", "true", "", nil, "card:101" ].each { |word| expect(say({ "Other Works" => word }).refused).to eq([ "Other Works" ]), word.inspect }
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
      (%w[app/services/older_products/decisions.rb app/services/older_products/classes.rb app/services/older_products/catalogue.rb app/services/older_products/fit.rb app/services/older_products/vendor.rb app/services/admin/inventory_vendor_list.rb] +
        %w[app/controllers/admin/inventory_decisions_controller.rb app/controllers/admin/inventory_vendors_controller.rb app/helpers/admin/older_products_helper.rb]).each do |path|
        expect(code(sources.fetch(path))).not_to match(/perform_later|perform_now|Http::|Shopify::Client|Seal::|Ai::|allow_mutations|Mutations|Imports::Decisions|ShopVariant|StockEntry|Purchase\b|Push\b|\.update!|\.update_all|\.delete|\.destroy/), path
      end
    end
  end

  it "writes the two tables of a person's words and no other" do
    tables = -> { ApplicationRecord.connection.tables.sort.without("schema_migrations", "ar_internal_metadata", "vendor_decisions", "older_product_decisions").to_h { |table| [ table, ApplicationRecord.connection.select_all("SELECT * FROM #{table} ORDER BY 1").to_a ] } }
    before = tables.call

    save(mira.id => "card:101", orrin.id => "left_out")
    vendor = OlderProducts::Vendor.new("Nimbus Studio", verdicts: classes.verdicts.values, units: {}, classes: classes)
    described_class.new(by: "anna@example.com").save_vendors({ "Nimbus Studio" => "not_suppliers" }, seen: { "Nimbus Studio" => vendor.signature }) { { "Nimbus Studio" => vendor } }

    expect([ OlderProductDecision.count, VendorDecision.count ]).to eq([ 2, 1 ])
    expect(tables.call).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
  end
end
