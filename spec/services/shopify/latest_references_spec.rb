require "rails_helper"

# The one reading a process keeps (#151): it is loaded again only where the
# table changed, and it is never older than a load of one's own would be.
RSpec.describe Shopify::References, ".latest" do
  include ShopifyHelpers

  def reference(name, type: "edition", **attributes)
    ShopReference.create!({ kind: "entry", reference_type: type, shop_id: "gid://shopify/Metaobject/#{type}-#{name}", handle: name.parameterize,
                            name: name, name_key: described_class.key(name), read_at: Time.current, data: { "categories" => { "Anime" => 1 } } }.merge(attributes))
  end

  def editions = described_class.latest.entries("edition").map(&:name)

  # The statements that read shop_references, the query cache's answers left out.
  def reads(&)
    found = []
    note = ->(*, payload) { found << payload[:sql] if payload[:sql].include?("shop_references") && !payload[:cached] }
    ActiveSupport::Notifications.subscribed(note, "sql.active_record", &)
    found
  end

  # A row's address alone is used again after a VACUUM, which no example
  # brings about reliably: the writing transaction must be part of the version.
  it "tells a row's version by its address and its writing transaction" do
    expect(described_class::VERSION.last).to include("ctid::text").and include("xmin::text")
  end

  describe "what it loads" do
    before { %w[Regular Deluxe].each { |name| reference(name) } }

    it "loads the rows once and afterwards asks for the table's version alone" do
      first = described_class.latest
      second = nil
      asked = reads { second = described_class.latest }

      expect(second).to equal(first)
      expect(asked.size).to eq(1)
      expect(asked.sole).to start_with("SELECT COUNT(*), SUM(hashtextextended(")
    end

    it "gives what a reading of its own gives" do
      stub_shop_references
      described_class.refresh!(client: shopify_client)
      kept = described_class.latest
      own = described_class.new

      %i[empty? read_at locations publications selling_plan_groups stock_location primary_locale other_locales translation_locales franchise_type categories
         standard_category standard_category_search].each { |name| expect([ name, kept.public_send(name) ]).to eq([ name, own.public_send(name) ]) }
      %w[franchise edition scale vendor_manufacturer unknown].each do |type|
        expect(kept.entries(type)).to eq(own.entries(type))
        own.entries(type).each { |row| expect(kept.entry(type, row.name)).to eq(own.entry(type, row.name)).and eq(row) }
      end
      expect([ kept.entry("unknown", "Regular"), kept.key?("unknown", "regular"), kept.entry("edition", "Nowhere") ]).to eq([ nil, false, nil ])
    end

    it "sees every write at the next use: a row changed without its time, added, removed, all removed and there again" do
      expect(editions).to eq(%w[Regular Deluxe])

      ShopReference.where(name: "Deluxe").update_all(name: "Exclusive")
      expect(editions).to eq(%w[Regular Exclusive])
      described_class.add_entry(type: "edition", shop_id: "gid://shopify/Metaobject/new", handle: "combo", name: "Combo")
      expect(editions).to eq(%w[Regular Exclusive Combo])
      ShopReference.where(name: "Regular").delete_all
      expect(editions).to eq(%w[Exclusive Combo])
      ShopReference.delete_all
      expect(described_class.latest).to be_empty
      expect(reads { described_class.latest }.size).to eq(1)
      reference("Regular")
      expect(editions).to eq(%w[Regular])
    end

    it "sees a new reading of the shop" do
      expect(editions).to eq(%w[Regular Deluxe])
      stub_shop_references
      described_class.refresh!(client: shopify_client)

      expect(editions).to eq(ShopReference.where(reference_type: "edition").order(:id).pluck(:name))
      expect(described_class.latest.stock_location).to be_present
    end

    it "keeps nothing of a write that was rolled back" do
      described_class.latest
      ShopReference.transaction(requires_new: true) do
        reference("Undone")
        ShopReference.where(name: "Regular").update_all(name: "Changed")
        expect(editions).to eq(%w[Changed Deluxe Undone])
        raise ActiveRecord::Rollback
      end

      expect(editions).to eq(%w[Regular Deluxe])
    end

    # Whichever of its statements another session's write follows.
    { "version" => :pick, "rows" => :new }.each do |read, statement|
      it "sees at the next use what was written right after it read the #{read}" do
        # Nothing kept by an earlier example: this use loads.
        described_class.instance_variable_set(:@latest, nil)
        written = false
        allow(statement == :pick ? ShopReference : described_class).to receive(statement).and_wrap_original do |original, *arguments|
          original.call(*arguments).tap { written ||= ShopReference.where(name: "Deluxe").update_all(name: "Second").positive? }
        end
        described_class.latest

        expect(written).to be(true)
        expect(editions).to eq(%w[Regular Second])
      end
    end
  end

  describe "what callers can do with it" do
    before { reference("Regular") }

    it "lets nobody change what the others are handed" do
      kept = described_class.latest
      row = kept.entry("edition", "Regular")

      expect(row).to be_readonly
      expect { row.name = "Other" }.to raise_error(FrozenError)
      expect { row.name << "!" }.to raise_error(FrozenError)
      expect { row.data["categories"]["Anime"] = 2 }.to raise_error(FrozenError)
      expect { kept.entries("edition") << row }.to raise_error(FrozenError)
      expect { row.update!(name_key: "other") }.to raise_error(StandardError)
      expect(ShopReference.sole).to have_attributes(name: "Regular", name_key: "regular")
    end

    it "leaves a reading of one's own as it was" do
      own = described_class.new

      expect(own.entry("edition", "Regular")).not_to be_readonly
      expect(own).not_to be_frozen
    end
  end

  it "is what the application asks for: no code loads a reading of its own" do
    found = Dir[Rails.root.join("{app,lib}/**/*.{rb,rake,erb}")].flat_map do |file|
      File.readlines(file).each_with_index.filter_map { |line, index| "#{file}:#{index + 1}" if line.match?(/\bReferences\.new\b(?!\(\w)/) }
    end

    expect(found).to eq([])
  end

  # What only separate database sessions can show.
  describe "between sessions" do
    self.use_transactional_tests = false

    before do
      ShopReference.delete_all
      reference("Regular")
    end

    after { ShopReference.delete_all }

    # Another thread with a connection of its own, as Puma's and the jobs' are.
    def elsewhere(&) = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&) }.value

    it "never hands another thread what a transaction has not committed, and hands it over once it has" do
      described_class.latest
      ShopReference.transaction do
        ShopReference.where(name: "Regular").update_all(name: "Uncommitted")
        expect(editions).to eq(%w[Uncommitted])
        expect(elsewhere { editions }).to eq(%w[Regular])
        expect(editions).to eq(%w[Uncommitted])
      end

      expect(elsewhere { editions }).to eq(%w[Uncommitted])
    end

    it "forgets what a transaction read of its own writes when it is rolled back" do
      ShopReference.transaction do
        ShopReference.where(name: "Regular").update_all(name: "Undone")
        expect(editions).to eq(%w[Undone])
        raise ActiveRecord::Rollback
      end

      expect(editions).to eq(%w[Regular])
      expect(elsewhere { editions }).to eq(%w[Regular])
    end

    it "is not answered from the query cache of a request after another session wrote" do
      ActiveRecord::Base.cache do
        ShopReference.order(:id).to_a
        expect(editions).to eq(%w[Regular])
        elsewhere { ShopReference.where(name: "Regular").update_all(name: "Written elsewhere") }

        expect(editions).to eq([ "Written elsewhere" ])
      end
      expect(elsewhere { editions }).to eq([ "Written elsewhere" ])
    end

    it "gives every thread a whole reading while another one writes" do
      names = Array.new(20) { |index| "Edition #{index}" }
      names.each { |name| reference(name) }
      failures = Queue.new
      readers = Array.new(3) do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            40.times do
              found = editions.drop(1).map { |name| name[/of (\d+)/, 1] }.uniq
              failures << found if found.size != 1
            end
          end
        end
      end
      15.times { |round| ShopReference.where.not(name: "Regular").update_all([ "name = split_part(name, ' of ', 1) || ' of ' || ?", round.to_s ]) }
      readers.each(&:join)

      expect(Array.new(failures.size) { failures.pop }.uniq).to eq([])
      expect(editions.last).to eq("Edition 19 of 14")
    end
  end
end
