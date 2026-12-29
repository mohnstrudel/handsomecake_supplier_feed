require "rails_helper"

# A person's words about the shop's older products, and since when the
# application knows a product (#51): rows that are only added, the latest
# of which holds.
RSpec.describe OlderProductDecision do
  let(:product) { "gid://shopify/Product/1" }

  def word(kind = "left_out", id: product, **attributes)
    described_class.create!(shopify_product_id: id, kind: kind, product_title: "Made-up Saga - Mira | by Nimbus Studio", vendor: "Nimbus Studio", decided_by: "anna@example.com", **attributes)
  end

  it "is never changed and never removed" do
    row = word

    expect { row.update!(kind: "none") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(row.reload).to have_attributes(kind: "left_out", left_out?: true, card?: false, none?: false, taken_back?: false)
  end

  it "gives the latest word of each product" do
    word
    latest = word("taken_back")
    other = word("none", id: "gid://shopify/Product/2")

    expect(described_class.latest).to eq(product => latest, "gid://shopify/Product/2" => other)
  end

  it "needs a kind it knows, a product of the shop and who decided" do
    expect { word("still_listed") }.to raise_error(ActiveRecord::RecordInvalid, /Kind is not included/)
    expect { word(id: "1") }.to raise_error(ActiveRecord::RecordInvalid, /Shopify product is invalid/)
    expect { word(decided_by: "") }.to raise_error(ActiveRecord::RecordInvalid, /Decided by can't be blank/)
  end

  it "names its card exactly where it is a card, in the database too" do
    supplier = create(:fnc_supplier)
    insert = ->(**row) { described_class.transaction(requires_new: true) { described_class.insert!({ shopify_product_id: product, product_title: "A", vendor: "B", decided_by: "c", created_at: Time.current }.merge(row)) } }

    expect { insert.call(kind: "card") }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_card_names_its_card/)
    expect { insert.call(kind: "card", card_external_id: "7") }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_card_names_its_card/)
    expect { insert.call(kind: "none", card_external_id: "7", supplier_id: supplier.id) }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_card_names_its_card/)
    expect { insert.call(kind: "gone") }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_kind_known/)
    expect { insert.call(kind: "none", shopify_product_id: "7") }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_product_is_a_product/)
    expect { insert.call(kind: "none", candidates: { "a" => 1 }) }.to raise_error(ActiveRecord::StatementInvalid, /older_product_decisions_candidates_are_a_list/)
    expect { insert.call(kind: "card", card_external_id: "7", supplier_id: supplier.id, candidates: %w[7 8]) }.to change(described_class, :count).by(1)
  end

  describe VendorDecision do
    def say(vendor, word, by: "anna@example.com") = described_class.create!(vendor: vendor, not_suppliers: word, decided_by: by)

    it "is never changed and never removed" do
      row = say("Other Works", true)

      expect { row.update!(not_suppliers: false) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it "gives the word that holds for each vendor: its latest row, by the vendor as written" do
      say("Other Works", true)
      back = say("Other Works", false, by: "ben@example.com")
      none = say("", true)
      say("other works", true)

      expect(described_class.current).to include("Other Works" => back, "" => none)
      expect(described_class.current.transform_values(&:not_suppliers)).to eq("Other Works" => false, "" => true, "other works" => true)
    end

    it "says one of four words, and writes not_suppliers beside it" do
      said = { decided_by: "anna@example.com", products: [ { "id" => product, "title" => "A" } ], known_as: "Nimbus Studio" }
      rows = [ [ "not_suppliers" ], [ "nothing_listed", :products ], [ "known_as", :known_as ], [ "taken_back" ] ].map do |word, *with|
        described_class.create!(vendor: "Other Works", word: word, **said.slice(:decided_by, *with)).reload
      end

      expect(rows.map { |row| [ row.word, row.not_suppliers ] }).to eq([ [ "not_suppliers", true ], [ "nothing_listed", false ], [ "known_as", false ], [ "taken_back", false ] ])
      expect(rows.map { |row| [ row.nothing_listed?, row.known_as?, row.taken_back? ] }).to eq([ [ false, false, false ], [ true, false, false ], [ false, true, false ], [ false, false, true ] ])
      expect([ rows[1].shown?(product), rows[1].shown?("gid://shopify/Product/2"), rows[0].shown?(product) ]).to eq([ true, false, false ])
      expect(described_class.current).to eq("Other Works" => rows.last)
    end

    it "refuses another word, a studio that is not named, and “nothing” of no product, in the database too" do
      say = ->(**row) { described_class.create!(vendor: "Other Works", decided_by: "anna@example.com", **row) }
      expect { say.(word: "maybe") }.to raise_error(ActiveRecord::RecordInvalid, /Word is not included/)
      expect { say.(word: "known_as") }.to raise_error(ActiveRecord::RecordInvalid, /Known as can't be blank/)
      expect { say.(word: "nothing_listed") }.to raise_error(ActiveRecord::RecordInvalid, /Products can't be blank/)

      insert = ->(**row) { described_class.transaction(requires_new: true) { described_class.insert!({ vendor: "A", not_suppliers: false, decided_by: "c", created_at: Time.current }.merge(row)) } }
      { "vendor_decisions_word_known" => { word: "maybe" }, "vendor_decisions_word_agrees" => { word: "not_suppliers" }, "vendor_decisions_known_as_names_a_studio" => { word: "known_as" },
        "vendor_decisions_nothing_listed_names_its_products" => { word: "nothing_listed" } }.each do |constraint, row|
        expect { insert.(**row) }.to raise_error(ActiveRecord::StatementInvalid, /#{constraint}/)
      end
      expect { insert.(word: "taken_back", known_as: "Nimbus Studio") }.to raise_error(ActiveRecord::StatementInvalid, /known_as_names_a_studio/)
      expect { insert.(word: "taken_back", not_suppliers: true) }.to raise_error(ActiveRecord::StatementInvalid, /word_agrees/)
      expect(described_class.count).to eq(0)
    end

    it "needs a yes or a no, and who said it" do
      expect { say("Other Works", nil) }.to raise_error(ActiveRecord::RecordInvalid, /Not suppliers is not included/)
      expect { say("Other Works", true, by: nil) }.to raise_error(ActiveRecord::RecordInvalid, /Decided by can't be blank/)
    end
  end

  describe ShopProductSighting do
    let(:first) { Time.utc(2026, 12, 20, 9) }

    it "notes when a product was first read, once: a later reading does not move it" do
      described_class.note!([ product, product, "gid://shopify/Product/2" ], at: first)
      described_class.note!([ product, "gid://shopify/Product/3" ], at: first + 2.days)
      described_class.note!([], at: first)

      expect(described_class.times).to eq(product => first, "gid://shopify/Product/2" => first, "gid://shopify/Product/3" => first + 2.days)
    end

    it "is never changed" do
      described_class.note!([ product ], at: first)

      expect { described_class.sole.update!(first_read_at: first + 1.day) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    it "is written when a complete reading of the shop's inventory is kept, with the reading's time, and by nothing of a reading that was not kept" do
      with_env("SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) do
        failed = ShopInventoryReading.request!(by: "anna@example.com", now: first - 1.hour)
        failed.fail!("Made-up reason.", now: first - 1.hour)
        expect(described_class.count).to eq(0)

        store_inventory([ inventory_row(1), inventory_row(2, product: 1), inventory_row(3, product: 2) ], at: first)
        store_inventory([ inventory_row(1), inventory_row(4, product: 3) ], at: first + 1.day)
      end

      expect(described_class.times).to eq(product => first, "gid://shopify/Product/2" => first, "gid://shopify/Product/3" => first + 1.day)
    end
  end
end
