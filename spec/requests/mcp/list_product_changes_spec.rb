require "rails_helper"

# The delta feed a scheduled client polls: "what is new or changed since my
# last run?" The cursor is the client's bookmark.
RSpec.describe "MCP tool list_product_changes", type: :request do
  let(:token) { issue_access_token }
  let(:supplier) { create(:fnc_supplier) }
  let(:tool) { FeedMcp::Tools::ListProductChanges }

  before { https! }

  def changes(**arguments) = tool_data("list_product_changes", arguments, token: token)

  def tool_error(**arguments)
    result = call_tool("list_product_changes", arguments, token: token)
    expect(result["isError"]).to be(true)
    expect(result).not_to have_key("structuredContent")
    result["content"].first["text"]
  end

  def published(changed_at, **attributes)
    create(:product, :published, supplier: supplier, published_at: changed_at, content_changed_at: changed_at, **attributes)
  end

  def record_change(product, type, at:)
    create(:product_change, product: product, change_type: type, detected_at: at)
  end

  # Reads page after page the way a client does and returns all entries.
  def read_all(limit:, **arguments)
    entries = []
    page = changes(limit: limit, **arguments)
    loop do
      entries.concat(page["products"])
      break page unless page["has_more"]

      page = changes(limit: limit, cursor: page["next_cursor"])
    end
    entries
  end

  describe "a first call" do
    it "lists every published product, oldest change first, as compact entries" do
      newer = published(2.hours.ago, original_title: "Newer")
      older = published(3.days.ago, original_title: "Older", external_id: "21577", min_full_price: BigDecimal("609"), max_full_price: BigDecimal("649.5"), currency: "USD")
      create(:product_variant, product: older)
      create_list(:product_image, 2, product: older)
      record_change(older, "created", at: older.content_changed_at)

      data = changes

      expect(data["products"].map { |entry| entry["id"] }).to eq([ older.id, newer.id ])
      expect(data["products"].first).to eq(
        "id" => older.id, "supplier" => "fnc", "external_id" => "21577", "title" => "Older", "source_url" => older.source_url,
        "availability" => "preorder", "extraction_status" => "complete", "needs_review" => false, "delisted_at" => nil,
        "first_picture_at" => nil, "published_at" => older.published_at.utc.iso8601, "content_changed_at" => older.content_changed_at.utc.iso8601,
        "variant_count" => 1, "image_count" => 2, "min_full_price" => "609.00", "max_full_price" => "649.50", "currency" => "USD",
        "change_types" => [ "created" ]
      )
      expect(data).to include("count" => 2, "has_more" => false, "limit" => 25, "order" => "content_changed_at asc, id asc")
      expect(data["next_cursor"]).to be_present
    end

    # #114: a client that mirrors the catalogue must learn of it, and one that announces news can tell it.
    it "delivers a listing that was old at first sight once, as created, with the dates that say it is no news" do
      stub_fnc_robots
      product = create(:product, supplier: supplier, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), first_seen_at: Time.utc(2027, 1, 10, 9))
      travel_to(Time.utc(2027, 1, 10, 10)) { Synchronization::ProductPersister.new(product, parse_fnc_product("messmer")).save! }

      travel_to(Time.utc(2027, 1, 10, 11)) do
        data = changes

        expect(data["products"].sole).to include(
          "id" => product.id, "change_types" => [ "created" ], "content_changed_at" => "2027-01-10T10:00:00Z",
          "first_picture_at" => "2026-11-30T13:56:14Z", "published_at" => "2026-11-30T13:56:14Z"
        )
        expect(changes(cursor: data["next_cursor"])).to include("products" => [], "has_more" => false)
      end
    end

    it "leaves out gallery and description: those come from get_product" do
      product = published(1.day.ago, description: "A long description")
      create(:product_image, product: product)

      entry = changes["products"].first

      expect(entry.keys).not_to include("description", "images", "variants", "features")
    end

    it "does not list products whose details were never extracted" do
      create(:product, supplier: supplier)
      create(:product, :failed, supplier: supplier)
      visible = published(1.day.ago)

      expect(changes["products"].map { |entry| entry["id"] }).to eq([ visible.id ])
    end

    it "lists a partially extracted product with its flags, and unknown values as null" do
      partial = published(1.day.ago, extraction_status: "partial", needs_review: true, min_full_price: nil, max_full_price: nil, currency: nil)

      entry = changes["products"].first

      expect(entry).to include("id" => partial.id, "extraction_status" => "partial", "needs_review" => true,
                               "min_full_price" => nil, "max_full_price" => nil, "currency" => nil)
    end

    it "lists a delisted product with the time it disappeared" do
      gone = published(2.days.ago, availability: "discontinued", delisted_at: 2.days.ago)
      record_change(gone, "delisted", at: gone.content_changed_at)

      entry = changes["products"].first

      expect(entry).to include("id" => gone.id, "availability" => "discontinued", "delisted_at" => gone.delisted_at.utc.iso8601, "change_types" => [ "delisted" ])
    end

    it "answers an empty feed with a cursor that picks up the first product later" do
      empty = changes
      expect(empty).to include("products" => [], "count" => 0, "has_more" => false)
      expect(empty["next_cursor"]).to be_present

      first = published(1.minute.ago)

      expect(changes(cursor: empty["next_cursor"])["products"].map { |entry| entry["id"] }).to eq([ first.id ])
    end
  end

  describe "paging" do
    it "returns every product exactly once across pages, also when timestamps are identical" do
      same = 3.hours.ago.change(usec: 123_456)
      products = [ published(5.hours.ago), published(same), published(same), published(same), published(1.hour.ago) ]

      first_page = changes(limit: 2)
      expect(first_page).to include("count" => 2, "has_more" => true, "limit" => 2)

      entries = read_all(limit: 2)
      expect(entries.map { |entry| entry["id"] }).to eq(products.map(&:id))
    end

    it "returns a cursor on the last page, and that cursor finds nothing until something changes" do
      published(1.day.ago)
      last_page = changes
      expect(last_page["has_more"]).to be(false)

      again = changes(cursor: last_page["next_cursor"])

      expect(again).to include("products" => [], "count" => 0, "has_more" => false)
      # The bookmark does not move while nothing happens: it can be stored and reused any number of times.
      expect(again["next_cursor"]).to eq(last_page["next_cursor"])
      expect(changes(cursor: again["next_cursor"])["next_cursor"]).to eq(last_page["next_cursor"])
    end

    it "honours the limit and caps it at 100" do
      create_list(:product, 3, :published, supplier: supplier)

      expect(changes(limit: 1)["count"]).to eq(1)
      expect(changes(limit: 100)["limit"]).to eq(100)
      expect(tool_error(limit: 101)).to include("limit")
      expect(tool_error(limit: 0)).to include("limit")
    end
  end

  describe "resuming with a stored cursor" do
    it "returns only what was published or changed after the previous run" do
      old = published(3.days.ago)
      changed_later = published(2.days.ago)
      bookmark = changes["next_cursor"]

      changed_later.update!(content_changed_at: 10.minutes.ago)
      record_change(changed_later, "price_change", at: changed_later.content_changed_at)
      record_change(changed_later, "availability_change", at: changed_later.content_changed_at)
      brand_new = published(5.minutes.ago)
      record_change(brand_new, "created", at: brand_new.content_changed_at)

      data = changes(cursor: bookmark)

      expect(data["products"].map { |entry| entry["id"] }).to eq([ changed_later.id, brand_new.id ])
      expect(data["products"].map { |entry| entry["id"] }).not_to include(old.id)
      expect(data["products"].first["change_types"]).to eq(%w[price_change availability_change])
      expect(data["products"].last["change_types"]).to eq([ "created" ])
    end

    it "lists a product again when it changes again, with the new changes only" do
      product = published(2.days.ago)
      record_change(product, "created", at: product.content_changed_at)
      first = changes
      expect(first["products"].first["change_types"]).to eq([ "created" ])

      product.update!(content_changed_at: 1.hour.ago)
      record_change(product, "gallery_change", at: product.content_changed_at)

      second = changes(cursor: first["next_cursor"])
      expect(second["products"].map { |entry| entry["id"] }).to eq([ product.id ])
      expect(second["products"].first["change_types"]).to eq([ "gallery_change" ])
    end

    it "attributes changes correctly when two products share a timestamp across a page boundary" do
      moment = 2.hours.ago.change(usec: 500_000)
      first, second = published(moment), published(moment)
      [ first, second ].each { |product| record_change(product, "created", at: moment) }

      page_one = changes(limit: 1)
      page_two = changes(limit: 1, cursor: page_one["next_cursor"])

      expect(page_one["products"].first).to include("id" => first.id, "change_types" => [ "created" ])
      expect(page_two["products"].first).to include("id" => second.id, "change_types" => [ "created" ])
    end

    it "keeps working across cursors of any age" do
      published(40.days.ago)
      bookmark = changes["next_cursor"]

      travel 30.days do
        late = published(1.day.ago)
        # The access token of a month ago has expired; the cursor has not.
        data = tool_data("list_product_changes", { cursor: bookmark }, token: issue_access_token)
        expect(data["products"].map { |entry| entry["id"] }).to eq([ late.id ])
      end
    end
  end

  describe "writes that happen while a client reads" do
    it "holds back changes that are only seconds old and delivers them on a later call" do
      freeze_time
      settled = published(1.minute.ago)
      fresh = published(2.seconds.ago)

      now = changes
      expect(now["products"].map { |entry| entry["id"] }).to eq([ settled.id ])
      expect(Time.iso8601(now["changes_until"])).to eq(5.seconds.ago.change(usec: 0))

      travel 10.seconds
      expect(changes(cursor: now["next_cursor"])["products"].map { |entry| entry["id"] }).to eq([ fresh.id ])
    end

    it "does not lose a change that becomes visible late with an earlier timestamp" do
      freeze_time
      published(1.minute.ago)
      # A change stamped two seconds ago is already visible ...
      visible = published(2.seconds.ago)
      bookmark = changes["next_cursor"]

      # ... while another transaction, stamped a second earlier, commits only now.
      committed_late = published(3.seconds.ago)

      travel 10.seconds
      expect(changes(cursor: bookmark)["products"].map { |entry| entry["id"] }).to eq([ committed_late.id, visible.id ])
    end

    it "uses the configured settle time" do
      freeze_time
      fresh = published(2.seconds.ago)

      allow(FeedSettings).to receive(:mcp_change_settle_seconds).and_return(0)

      expect(changes["products"].map { |entry| entry["id"] }).to eq([ fresh.id ])
    end
  end

  describe "arguments" do
    it "starts at `since` (inclusive) when there is no cursor yet" do
      published(3.days.ago)
      at = 2.days.ago.change(usec: 0)
      on_the_mark = published(at)
      after = published(1.day.ago)

      data = changes(since: at.utc.iso8601)

      expect(data["products"].map { |entry| entry["id"] }).to eq([ on_the_mark.id, after.id ])
      expect(changes(since: 1.hour.ago.utc.iso8601)).to include("products" => [], "has_more" => false)
    end

    it "accepts a plain date and a null for optional arguments" do
      product = published(Time.utc(2026, 12, 1, 10))
      published(Time.utc(2026, 11, 30, 23))

      expect(changes(since: "2026-12-01", cursor: nil, supplier: nil, limit: nil)["products"].map { |entry| entry["id"] }).to eq([ product.id ])
    end

    it "explains a `since` that is not a timestamp" do
      expect(tool_error(since: "last week")).to include("ISO 8601")
    end

    it "does not accept cursor and since together" do
      bookmark = changes["next_cursor"]

      expect(tool_error(cursor: bookmark, since: 1.day.ago.utc.iso8601)).to include("either cursor or since")
    end

    it "filters by supplier and explains an unknown one" do
      mine = published(1.day.ago)
      create(:product, :published, supplier: create(:supplier, slug: "other"))

      expect(changes(supplier: "fnc")["products"].map { |entry| entry["id"] }).to eq([ mine.id ])
      expect(changes(supplier: "FNC ")["count"]).to eq(1)
      message = tool_error(supplier: "nope")
      expect(message).to include("Unknown supplier").and include("fnc").and include("other")
    end

    it "explains a cursor that is damaged or belongs to another listing" do
      published(1.day.ago)
      rest_cursor = Api::CursorPaginator.cursor_at(order_column: "published_at", value: 1.day.ago, id: 1)

      [ "garbage", rest_cursor, changes["next_cursor"].chop ].each do |cursor|
        expect(tool_error(cursor: cursor)).to include("cursor is not valid")
      end
    end

    it "rejects arguments it does not know" do
      expect(tool_error(page: 2)).to include("additional property")
    end
  end

  it "returns results that match the announced output schema" do
    product = published(1.day.ago)
    record_change(product, "created", at: product.content_changed_at)
    published(2.days.ago, min_full_price: nil, max_full_price: nil, currency: nil, external_id: nil)

    expect { tool.output_schema.validate_result(changes) }.not_to raise_error
    expect { tool.output_schema.validate_result(changes(since: Time.current.utc.iso8601)) }.not_to raise_error
  end
end
