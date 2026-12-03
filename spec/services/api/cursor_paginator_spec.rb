require "rails_helper"

RSpec.describe Api::CursorPaginator do
  let(:supplier) { create(:supplier) }
  let(:base_time) { Time.utc(2026, 11, 1, 12, 0, 0) }

  def published_product(published_at, **attributes)
    create(:product, :published, supplier: supplier, published_at: published_at, content_changed_at: published_at, **attributes)
  end

  def paginate(scope = Product.all, order_column: "published_at", limit: 2, **options)
    described_class.new(scope, order_column: order_column, limit: limit, **options).page
  end

  # Follows next_cursor until the last page and returns the pages.
  def walk(scope = Product.all, **options)
    pages = []
    cursor = nil
    loop do
      page = paginate(scope, cursor: cursor, **options)
      pages << page
      break unless page.has_more

      cursor = page.next_cursor
      raise "pagination does not terminate" if pages.size > 100
    end
    pages
  end

  def cursor_for(payload)
    Base64.urlsafe_encode64(JSON.generate(payload), padding: false)
  end

  def decode(cursor)
    JSON.parse(Base64.urlsafe_decode64(cursor))
  end

  describe "#page" do
    it "orders by the column and then by id, newest first" do
      older = published_product(base_time - 2.hours)
      tie_a = published_product(base_time)
      tie_b = published_product(base_time)
      newest = published_product(base_time + 1.hour)

      page = paginate(limit: 10)

      expect(page.records).to eq([ newest, tie_b, tie_a, older ])
      expect(tie_b.id).to be > tie_a.id
    end

    it "returns at most `limit` records and reports whether more exist" do
      products = Array.new(3) { |index| published_product(base_time + index.minutes) }

      page = paginate(limit: 2)

      expect(page.records).to eq(products.reverse.first(2))
      expect(page.limit).to eq(2)
      expect(page.has_more).to be(true)
      expect(page.next_cursor).to be_a(String).and be_present
    end

    it "has no next cursor when the page holds exactly the remaining records" do
      Array.new(2) { |index| published_product(base_time + index.minutes) }

      page = paginate(limit: 2)

      expect(page.records.size).to eq(2)
      expect(page.has_more).to be(false)
      expect(page.next_cursor).to be_nil
    end

    it "returns an empty last page for an empty scope" do
      page = paginate(Product.none)

      expect(page.records).to eq([])
      expect(page.has_more).to be(false)
      expect(page.next_cursor).to be_nil
    end

    it "skips rows whose order column is NULL" do
      published = published_product(base_time)
      create(:product, supplier: supplier, published_at: nil)

      expect(paginate(limit: 10).records).to eq([ published ])
    end

    it "treats a blank cursor as the first page" do
      product = published_product(base_time)

      expect(paginate(cursor: nil).records).to eq([ product ])
      expect(paginate(cursor: "").records).to eq([ product ])
    end

    it "keeps the conditions of the scope and replaces its ordering" do
      other_supplier = create(:supplier)
      mine = Array.new(3) { |index| published_product(base_time + index.minutes) }
      create(:product, :published, supplier: other_supplier, published_at: base_time + 10.minutes)

      scope = Product.where(supplier: supplier).order(:original_title)
      pages = walk(scope, limit: 2)

      expect(pages.flat_map(&:records)).to eq(mine.reverse)
    end

    it "qualifies the columns so that joined scopes are not ambiguous" do
      products = Array.new(3) { |index| published_product(base_time + index.minutes) }

      pages = walk(Product.for_supplier_slug(supplier.slug), limit: 2)

      expect(pages.flat_map(&:records)).to eq(products.reverse)
    end

    it "supports ascending order" do
      first = published_product(base_time)
      second = published_product(base_time)
      third = published_product(base_time + 1.minute)

      pages = walk(direction: :asc, limit: 1)

      expect(pages.flat_map(&:records)).to eq([ first, second, third ])
    end

    it "pages over another model and column" do
      runs = Array.new(3) { |index| create(:sync_run, supplier: supplier, started_at: base_time + index.minutes) }

      pages = walk(SyncRun.all, order_column: "started_at", limit: 2)

      expect(pages.flat_map(&:records)).to eq(runs.reverse)
    end
  end

  describe "walking the pages" do
    it "returns every record exactly once, in order" do
      products = Array.new(7) { |index| published_product(base_time + index.minutes) }

      pages = walk(limit: 3)

      expect(pages.map { |page| page.records.size }).to eq([ 3, 3, 1 ])
      expect(pages.flat_map(&:records)).to eq(products.reverse)
      expect(pages.map(&:has_more)).to eq([ true, true, false ])
      expect(pages.last.next_cursor).to be_nil
    end

    it "breaks ties on the same timestamp by id without skipping or repeating a record" do
      older = published_product(base_time - 1.day)
      ties = Array.new(5) { published_product(base_time) }
      newer = published_product(base_time + 1.day)
      expected = [ newer, *ties.sort_by(&:id).reverse, older ]

      (1..7).each do |limit|
        records = walk(limit: limit).flat_map(&:records)

        expect(records).to eq(expected), "limit #{limit} returned #{records.map(&:id)}"
      end
    end

    it "distinguishes timestamps that differ by one microsecond" do
      precise = Time.utc(2026, 11, 1, 12, 0, Rational(123_456, 1_000_000))
      products = [
        published_product(precise),
        published_product(precise + Rational(1, 1_000_000)),
        published_product(precise + Rational(2, 1_000_000))
      ]

      records = walk(limit: 1).flat_map(&:records)

      expect(records).to eq(products.reverse)
    end

    it "is not disturbed by records inserted at the head between two requests" do
      products = Array.new(4) { |index| published_product(base_time + index.minutes) }
      first_page = paginate(limit: 2)

      published_product(base_time + 1.hour)
      second_page = paginate(limit: 2, cursor: first_page.next_cursor)

      expect(first_page.records + second_page.records).to eq(products.reverse)
      expect(second_page.has_more).to be(false)
    end

    it "does not repeat a record when an earlier record is removed between two requests" do
      products = Array.new(4) { |index| published_product(base_time + index.minutes) }
      first_page = paginate(limit: 2)

      first_page.records.first.destroy!
      second_page = paginate(limit: 2, cursor: first_page.next_cursor)

      expect(second_page.records).to eq(products.first(2).reverse)
    end
  end

  describe "the cursor" do
    before { Array.new(3) { |index| published_product(base_time + index.minutes) } }

    let(:cursor) { paginate(limit: 1).next_cursor }

    it "is an opaque URL-safe token" do
      expect(cursor).to match(/\A[A-Za-z0-9_-]+\z/)
    end

    it "encodes the ordering, the position and the id of the last returned row" do
      last = paginate(limit: 1).records.last

      expect(decode(cursor)).to eq("o" => "published_at:desc", "v" => last.published_at.utc.iso8601(6), "id" => last.id)
    end

    it "is rejected for a different order column" do
      expect { paginate(order_column: "content_changed_at", cursor: cursor) }.to raise_error(described_class::InvalidCursor)
      expect { paginate(order_column: "first_seen_at", cursor: cursor) }.to raise_error(described_class::InvalidCursor)
    end

    it "is rejected for the opposite direction" do
      expect { paginate(direction: :asc, cursor: cursor) }.to raise_error(described_class::InvalidCursor)
    end

    it "is accepted again for the ordering it was issued for" do
      expect { paginate(cursor: cursor) }.not_to raise_error
    end

    {
      "text that is not base64" => "not a cursor!!",
      "base64 that is not JSON" => Base64.urlsafe_encode64("definitely not json", padding: false),
      "binary garbage" => Base64.urlsafe_encode64("\xFF\xFE\x00\x01".b, padding: false),
      "a JSON array" => Base64.urlsafe_encode64("[1,2,3]", padding: false),
      "a JSON string" => Base64.urlsafe_encode64('"published_at:desc"', padding: false),
      "a JSON null" => Base64.urlsafe_encode64("null", padding: false),
      "an empty JSON object" => Base64.urlsafe_encode64("{}", padding: false),
      "a truncated cursor" => :truncated
    }.each do |description, value|
      it "raises InvalidCursor for #{description}" do
        value = cursor[0, cursor.length / 2] if value == :truncated

        expect { paginate(cursor: value) }.to raise_error(described_class::InvalidCursor)
      end
    end

    it "raises InvalidCursor when the ordering is missing" do
      forged = cursor_for("v" => base_time.iso8601(6), "id" => 1)

      expect { paginate(cursor: forged) }.to raise_error(described_class::InvalidCursor)
    end

    it "raises InvalidCursor when the id is missing or not an integer" do
      [ nil, "1", 1.5, [ 1 ], { "id" => 1 }, "1 OR 1=1" ].each do |id|
        forged = cursor_for("o" => "published_at:desc", "v" => base_time.iso8601(6), "id" => id)

        expect { paginate(cursor: forged) }.to raise_error(described_class::InvalidCursor), "id #{id.inspect} was accepted"
      end
    end

    it "raises InvalidCursor when the position is not a timestamp" do
      [ nil, "", "yesterday", "2026-99-99T00:00:00Z", 12_345, "'; DROP TABLE products; --" ].each do |value|
        forged = cursor_for("o" => "published_at:desc", "v" => value, "id" => 1)

        expect { paginate(cursor: forged) }.to raise_error(described_class::InvalidCursor), "position #{value.inspect} was accepted"
      end
    end

    it "does not let a forged cursor inject SQL" do
      forged = cursor_for("o" => "published_at:desc", "v" => "2026-11-01T12:00:00Z') OR 1=1 --", "id" => 1)

      expect { paginate(cursor: forged) }.to raise_error(described_class::InvalidCursor)
      expect(Product.count).to eq(3)
    end
  end

  describe "the resume cursor" do
    def poll(cursor = nil, **options)
      paginate(Product.published, order_column: "content_changed_at", direction: :asc, cursor: cursor, **options)
    end

    it "points behind the last returned row, also on the last page where next_cursor is nil" do
      first = published_product(base_time)
      second = published_product(base_time + 1.minute)

      page = poll(limit: 5)

      expect(page.records).to eq([ first, second ])
      expect(page.next_cursor).to be_nil
      expect(decode(page.resume_cursor)).to eq("o" => "content_changed_at:asc", "v" => (base_time + 1.minute).iso8601(6), "id" => second.id)
    end

    it "equals next_cursor while more rows are waiting" do
      3.times { |index| published_product(base_time + index.minutes) }

      page = poll(limit: 2)

      expect(page.has_more).to be(true)
      expect(page.resume_cursor).to eq(page.next_cursor)
    end

    it "repeats the cursor that was passed in when the page is empty" do
      published_product(base_time)
      bookmark = poll.resume_cursor

      empty = poll(bookmark)

      expect(empty.records).to be_empty
      expect(empty.resume_cursor).to eq(bookmark)
    end

    it "is nil only when there is neither a row nor a cursor" do
      expect(poll.resume_cursor).to be_nil
    end

    it "finds rows that appear after it was issued" do
      published_product(base_time)
      bookmark = poll.resume_cursor

      later = published_product(base_time + 1.hour)

      expect(poll(bookmark).records).to eq([ later ])
    end

    it "does not change what the descending listings of the REST API return" do
      products = Array.new(3) { |index| published_product(base_time + index.minutes) }

      page = paginate(limit: 5)

      expect(page.records).to eq(products.reverse)
      expect(page.next_cursor).to be_nil
      expect(page.has_more).to be(false)
    end
  end

  describe ".cursor_at" do
    it "builds a cursor for a point in time: ascending, everything from that moment on follows it" do
      before = published_product(base_time - 1.second)
      at = published_product(base_time)
      after = published_product(base_time + 1.second)

      cursor = described_class.cursor_at(order_column: "content_changed_at", value: base_time, direction: :asc)
      page = paginate(order_column: "content_changed_at", direction: :asc, cursor: cursor, limit: 5)

      expect(page.records).to eq([ at, after ])
      expect(page.records).not_to include(before)
    end

    it "keeps microseconds and normalises the zone to UTC" do
      moment = Time.new(2026, 11, 1, 13, 0, 0.123456r, "+01:00")

      cursor = described_class.cursor_at(order_column: "content_changed_at", value: moment, id: 7, direction: :asc)

      expect(decode(cursor)).to eq("o" => "content_changed_at:asc", "v" => "2026-11-01T12:00:00.123456Z", "id" => 7)
    end
  end

  describe "#position" do
    it "is the decoded position of the cursor, or nil without one" do
      cursor = described_class.cursor_at(order_column: "published_at", value: base_time, id: 12)

      expect(described_class.new(Product.all, order_column: "published_at", limit: 1, cursor: cursor).position).to eq([ base_time, 12 ])
      expect(described_class.new(Product.all, order_column: "published_at", limit: 1).position).to be_nil
    end

    it "rejects a cursor of another ordering" do
      cursor = described_class.cursor_at(order_column: "published_at", value: base_time, id: 12)

      expect { described_class.new(Product.all, order_column: "content_changed_at", limit: 1, cursor: cursor).position }
        .to raise_error(described_class::InvalidCursor)
    end
  end

  describe "the order column" do
    it "must be a column of the model, so nothing else can reach the ORDER BY clause" do
      expect { described_class.new(Product.all, order_column: "published_at; DROP TABLE products", limit: 5) }
        .to raise_error(ArgumentError, /no column/)
    end
  end
end
