require "rails_helper"

# The one write of the page "Franchises" (#115; owner, 2026-12-23: "nach dem
# Confirm soll ein Push an Shopify erfolgen"): the entry of a franchise a
# person confirmed, against the shop that can be written to. Every guard of
# the write has its example here: the fresh and complete reading before it,
# the one mutation sent once, the read-back, the lock, and an outcome that
# is not known and sends nothing by itself.
RSpec.describe Franchises::ShopEntry do
  include ShopifyHelpers

  attr_reader :shop

  let(:franchise) { create(:franchise, name: "Sakamoto Days", origin: "model", status: "confirmed") }

  # The shop, and its references read into the database as a push would.
  def open_shop(**options)
    @shop = WritableShop.new(self, **options)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
    WebMock.reset_executed_requests!
    franchise
  end

  def give_entry(shown: [], client: shopify_client(allow_mutations: true)) = described_class.new(client: client).call(franchise, shown: shown)
  def created = shop.sent("CreateEntry")
  def statuses(result) = result.steps.map { |step| [ step["name"], step["status"] ] }
  def references = Shopify::References.new

  describe "a franchise the shop has no entry for" do
    before { open_shop }

    it "is created with its name and nothing else, linked at once, and read back" do
      result = give_entry

      entry = shop.entries.sole
      expect(result).to have_attributes(status: "created", shopify_metaobject_id: entry["id"], similar: [], detail: "The entry \"Sakamoto Days\" was created, and the shop shows it.")
      expect(created).to eq([ { "metaobject" => { "type" => "franchise", "fields" => [ { "key" => "name", "value" => "Sakamoto Days" } ], "capabilities" => { "publishable" => { "status" => "ACTIVE" } } } } ])
      expect(entry).to include("displayName" => "Sakamoto Days", "type" => "franchise", "status" => "ACTIVE")
      expect(franchise.reload).to have_attributes(shopify_metaobject_id: entry["id"], status: "confirmed")
      # The next plan finds it without another reading of the references.
      expect(references.franchise_entry(franchise)).to have_attributes(shop_id: entry["id"], name: "Sakamoto Days", reference_type: "franchise", data: { "created_by_import" => true })
    end

    it "reads first, sends one mutation, and reads back: the scopes, the type, every entry, the creation, the entry" do
      result = give_entry

      expect(shopify_operations).to eq(%w[PushScopes PushEntryType PushEntries CreateEntry PushEntry])
      expect(shop.mutations.map(&:first)).to eq(%w[CreateEntry])
      expect(statuses(result)).to eq([ %w[scopes ok], %w[definition ok], %w[entries ok], %w[create_entry ok], %w[read_back ok] ])
      expect(result.steps.detect { |step| step["name"] == "entries" }["about"]).to eq("read" => 3)
      expect(result.steps.detect { |step| step["name"] == "create_entry" }).to include("operation" => "CreateEntry", "variables" => created.sole)
    end

    it "creates the name that stands in titles, not the official name or a spelling" do
      franchise.update!(official_name: "SAKAMOTO DAYS: The Complete Story")
      Franchises::Directory.new.add_alias(franchise, "SakaDays")

      give_entry

      expect(created.sole.dig("metaobject", "fields")).to eq([ { "key" => "name", "value" => "Sakamoto Days" } ])
    end

    it "is \"created\" only where the shop shows the entry with that name" do
      shop.on("CreateEntry") { shop.entries.last["displayName"] = "Something else" }

      result = give_entry

      expect(result).to have_attributes(status: "unknown", shopify_metaobject_id: shop.entries.sole["id"])
      expect(result.detail).to eq("The shop accepted the entry and does not show it as a franchise named \"Sakamoto Days\" (it shows \"Something else\"). The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).")
      expect(statuses(result).last).to eq(%w[read_back failed])
      expect(franchise.reload.shopify_metaobject_id).to eq(shop.entries.sole["id"])
    end

    it "is not known where the shop accepted the creation and does not have the entry afterwards" do
      shop.forget("CreateEntry")

      result = give_entry

      expect(result.status).to eq("unknown")
      expect(result.detail).to eq("The shop accepted the entry and does not show it as a franchise named \"Sakamoto Days\". The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).")
      expect(created.size).to eq(1)
    end
  end

  describe "the reading before the write" do
    before { open_shop }

    it "links the entry the shop has under that name, however it is written, and creates nothing" do
      entry = shop.add_entry("franchise", "SAKAMOTO-DAYS")

      result = give_entry

      expect(result).to have_attributes(status: "linked", shopify_metaobject_id: entry["id"], detail: "The shop already had the entry \"SAKAMOTO-DAYS\": it is linked now, and nothing was created.")
      expect(shop.mutations).to be_empty
      expect(shopify_operations).to eq(%w[PushScopes PushEntryType PushEntries])
      expect(franchise.reload.shopify_metaobject_id).to eq(entry["id"])
      expect(references.franchise_entry(franchise)).to have_attributes(shop_id: entry["id"], name: "SAKAMOTO-DAYS")
    end

    it "links the entry of the official name, and of a known spelling" do
      franchise.update!(official_name: "Sakamoto Days: The Hitman")
      entry = shop.add_entry("franchise", "Sakamoto Days - The Hitman")
      expect(give_entry).to have_attributes(status: "linked", shopify_metaobject_id: entry["id"])

      other = create(:franchise, name: "Tensura", status: "confirmed")
      Franchises::Directory.new.add_alias(other, "That Time I Got Reincarnated as a Slime")
      spelled = shop.add_entry("franchise", "That time I got reincarnated as a slime")
      expect(described_class.new(client: shopify_client(allow_mutations: true)).call(other)).to have_attributes(status: "linked", shopify_metaobject_id: spelled["id"])
      expect(shop.mutations).to be_empty
    end

    it "stops at two entries of the name: which one is meant is not guessed, and nothing is created or linked" do
      shop.add_entry("franchise", "Sakamoto Days")
      shop.add_entry("franchise", "sakamoto days", handle: "sakamoto-days-1")

      result = give_entry

      expect(result.status).to eq("blocked")
      expect(result.detail).to eq(
        "The shop has 2 entries that could be \"Sakamoto Days\" (\"Sakamoto Days\", \"sakamoto days\"), and the app does not guess which one is meant. " \
        "Remove one of them in Shopify, then open a product's page and press \"Read the shop's entries again\". Nothing was sent."
      )
      expect(shop.mutations).to be_empty
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "stops at an entry of the name that is another franchise's in the directory" do
      entry = shop.add_entry("franchise", "Sakamoto Days")
      create(:franchise, name: "Sakamoto", shopify_metaobject_id: entry["id"])

      result = give_entry

      expect(result).to have_attributes(status: "blocked", detail: "The shop's entry \"Sakamoto Days\" already belongs to \"Sakamoto\" in this list. If \"Sakamoto Days\" is the same franchise, " \
                                                                 "choose \"Sakamoto\" under \"is the same as …\" in the row of \"Sakamoto Days\". Nothing was sent.")
      expect(shop.mutations).to be_empty
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "reads every page: an entry on the second page is linked" do
      first = ShopifyHelpers.page([ ShopifyHelpers.entry(101, "elden-ring", "Elden Ring") ], more: true, cursor: "c1")
      second = ShopifyHelpers.page([ ShopifyHelpers.entry(777, "sakamoto-days", "Sakamoto Days") ])
      shop.respond("PushEntries") { |variables| shopify_ok({ "metaobjects" => variables["after"] == "c1" ? second : first }) }

      result = give_entry

      expect(result).to have_attributes(status: "linked", shopify_metaobject_id: "gid://shopify/Metaobject/777")
      expect(shopify_requests.select { |body| Shopify::Document.name(body["query"]) == "PushEntries" }.map { |body| body["variables"] }).to eq(
        [ { "type" => "franchise", "first" => 250, "after" => nil }, { "type" => "franchise", "first" => 250, "after" => "c1" } ]
      )
      expect(shop.mutations).to be_empty
    end

    it "creates nothing on a reading that does not end, comes without its end, or fails" do
      endless = shopify_ok({ "metaobjects" => ShopifyHelpers.page([], more: true, cursor: "again") })
      cut = shopify_ok({ "metaobjects" => { "nodes" => [] } })
      { endless => "The shop's list of franchises did not end after 40 pages. Nothing was sent.",
        cut => "The shop's list of franchises came without its end. Nothing was sent.",
        { status: 500, body: "" } => "Reading the shop failed: Shopify answered HTTP 500 (RequestError). Nothing was sent." }.each do |answer, detail|
        shop.respond("PushEntries", answer)

        expect(give_entry).to have_attributes(status: "failed", detail: detail)
      end
      expect(shop.mutations).to be_empty
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "rests on its own reading, not on the stored references: an entry a person created since is found" do
      entry = shop.add_entry("franchise", "Sakamoto Days")
      expect(references.entry("franchise", "Sakamoto Days")).to be_nil

      expect(give_entry).to have_attributes(status: "linked", shopify_metaobject_id: entry["id"])
    end
  end

  describe "a similar entry of the shop" do
    before { open_shop }

    it "stops the creation where the page had not shown it, and names it for the page" do
      near = shop.add_entry("franchise", "Sakamoto Day")
      part = shop.add_entry("franchise", "Sakamoto")

      result = give_entry

      expect(result.status).to eq("similar")
      expect(result.similar).to eq([ { "id" => near["id"], "name" => "Sakamoto Day", "handle" => "sakamoto-day" }, { "id" => part["id"], "name" => "Sakamoto", "handle" => "sakamoto" } ])
      # What happened, and no button: the page says what to do, from what holds when it is read.
      expect(result.detail).to eq("The shop has entries with a similar name that the page had not shown yet: \"Sakamoto Day\", \"Sakamoto\". Nothing was sent.")
      expect(shop.mutations).to be_empty
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "still stops where the page showed only some of them" do
      near = shop.add_entry("franchise", "Sakamoto Day")
      part = shop.add_entry("franchise", "Sakamoto")

      result = give_entry(shown: [ near["id"] ])

      expect(result.status).to eq("similar")
      expect(result.detail).to eq("The shop has an entry with a similar name that the page had not shown yet: \"Sakamoto\". Nothing was sent.")
      expect(result.similar.map { |entry| entry["id"] }).to eq([ near["id"], part["id"] ])
      expect(shop.mutations).to be_empty
    end

    it "does not stop a person for good: once the button carried every one of them, the entry is created" do
      near = shop.add_entry("franchise", "Sakamoto Day")
      part = shop.add_entry("franchise", "Sakamoto")

      result = give_entry(shown: [ part["id"], near["id"], "gid://shopify/Metaobject/1" ])

      expect(result).to have_attributes(status: "created")
      expect(result.similar.map { |entry| entry["name"] }).to eq([ "Sakamoto Day", "Sakamoto" ])
      expect(created.size).to eq(1)
    end

    it "is similar to the official name as well, and never the franchise's own spellings" do
      franchise.update!(official_name: "The Order of Assassins")
      shop.add_entry("franchise", "Order of Assassins")

      expect(give_entry.status).to eq("similar")
    end
  end

  describe "what stands in the way before anything is sent" do
    it "is a type that requires more than a name: nothing is sent, and the sentence names the fields" do
      open_shop
      shop.required_fields = %w[collection seo_image]

      result = give_entry

      expect(result).to have_attributes(
        status: "blocked",
        detail: "The shop wants more than a name for a new franchise (it requires: collection, seo_image), and the app fills in the name only. " \
                "Create \"Sakamoto Days\" in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\". Nothing was sent."
      )
      expect(shopify_operations).to eq(%w[PushScopes PushEntryType])
      expect(shop.mutations).to be_empty
    end

    it "is a type whose required field is the name itself: that is a name and nothing more" do
      open_shop
      shop.required_fields = %w[name]

      expect(give_entry.status).to eq("created")
    end

    it "is a type without a field for the name, or one the shop does not know" do
      open_shop
      shop.name_field = nil
      expect(give_entry.detail).to start_with("The app could not find out how the shop names a franchise: the shop has no such list, or the list has no field for the name. Create \"Sakamoto Days\" in Shopify")

      shop.respond("PushEntryType", shopify_ok({ "metaobjectDefinitionByType" => nil }))
      expect(give_entry.status).to eq("blocked")
      expect(shop.mutations).to be_empty
    end

    it "is a scope the shop has not granted" do
      open_shop(scopes: Shopify::Scopes::INSPECTION + Shopify::Scopes::WRITING)

      result = give_entry

      expect(result).to have_attributes(status: "blocked", detail: "The app may not create entries in the shop yet: the shop has to grant it the permission write_metaobjects (approve the app's new version in Shopify). Nothing was sent.")
      expect(shopify_operations).to eq(%w[PushScopes])
    end

    it "is a franchise that is not confirmed, or has its entry: no request at all" do
      open_shop
      franchise.update!(status: "proposed")
      expect(give_entry).to have_attributes(status: "blocked", detail: "\"Sakamoto Days\" is not confirmed. Nothing was sent.")

      franchise.update!(status: "confirmed", shopify_metaobject_id: "gid://shopify/Metaobject/9")
      expect(give_entry).to have_attributes(status: "blocked", detail: "\"Sakamoto Days\" has its entry in the shop already. Nothing was sent.")
      expect(shopify_requests).to be_empty
    end

    it "is a database without the shop's references: the kind of entry is read from them, not written into the code" do
      @shop = WritableShop.new(self)

      expect(give_entry).to have_attributes(status: "blocked", detail: described_class::NO_TYPE)
      expect(shopify_requests).to be_empty
    end

    it "is another creation under way: one at a time, under the lock" do
      open_shop
      allow(Franchises::Lock).to receive(:with_entries).and_yield(false)

      expect(give_entry).to have_attributes(status: "blocked", detail: described_class::BUSY, steps: [])
      expect(shopify_requests).to be_empty
    end

    it "holds the lock from the first reading to the read-back" do
      open_shop
      held = []
      allow(Franchises::Lock).to receive(:with_entries).and_wrap_original do |original, &block|
        original.call do |acquired|
          held << shopify_requests.size
          block.call(acquired).tap { held << shopify_requests.size }
        end
      end

      give_entry

      expect(held).to eq([ 0, 5 ])
    end

    it "is a client that only reads: the creation is refused before it leaves the process" do
      open_shop

      result = give_entry(client: shopify_client)

      expect(result.status).to eq("failed")
      expect(result.detail).to start_with("The shop did not carry the request out: This client only reads.")
      expect(shop.mutations).to be_empty
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end
  end

  describe "a creation the shop does not carry out" do
    before { open_shop }

    it "is refused by the shop: nothing is created or linked" do
      shop.refuse("CreateEntry", "Name has already been taken", field: [ "metaobject", "fields" ])

      result = give_entry

      expect(result).to have_attributes(status: "refused", detail: "The shop refused the entry: Name has already been taken. Nothing was created.", shopify_metaobject_id: nil)
      expect(statuses(result).last).to eq(%w[create_entry refused])
      expect(franchise.reload.shopify_metaobject_id).to be_nil
      expect(shopify_operations.last).to eq("CreateEntry")
    end

    it "is denied for a missing permission: the shop says it ran nothing" do
      shop.respond("CreateEntry", shopify_denied("metaobjectCreate", "write_metaobjects"))

      result = give_entry

      expect(result.status).to eq("failed")
      expect(result.detail).to start_with("The shop did not carry the request out: Access denied for metaobjectCreate field.").and end_with("Nothing was created.")
      expect(created.size).to eq(1)
    end
  end

  # A request that failed proves nothing either way (AGENTS.md): it is sent
  # once, and what follows is a person's look and a new reading.
  describe "a creation whose outcome is not known" do
    before { open_shop }

    it "is a timeout after the shop carried it out: sent once, nothing linked, and nothing sent again by itself" do
      shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }

      result = give_entry

      expect(result.status).to eq("unknown")
      expect(result.detail).to start_with("The request to create the entry failed (").and end_with("so the app does not know whether the shop created it. Nothing is sent again by itself. Look in Shopify (Content, Metaobjects) whether the entry is there.")
      expect(created.size).to eq(1)
      expect(a_request(:post, shopify_url).with { |request| request.body.include?("metaobjectCreate") }).to have_been_made.once
      expect(statuses(result).last).to eq(%w[create_entry unknown])
      expect(franchise.reload.shopify_metaobject_id).to be_nil
      expect(shopify_operations.last).to eq("CreateEntry")
    end

    it "is found by the next attempt's reading, which links the entry the shop has and sends nothing" do
      shop.on("CreateEntry") { raise Faraday::TimeoutError, "execution expired" }
      give_entry
      shop.on("CreateEntry") { }

      result = give_entry

      expect(result).to have_attributes(status: "linked", shopify_metaobject_id: shop.entries.sole["id"])
      expect(created.size).to eq(1)
      expect(shop.entries.size).to eq(1)
    end

    it "is a 5xx or a broken connection: sent once at the transport level, whatever the HTTP client's retries are for a query" do
      [ { status: 502, body: "" }, { status: 500, body: "" } ].each do |answer|
        shop.respond("CreateEntry", answer)
        WebMock.reset_executed_requests!

        expect(give_entry.status).to eq("unknown")
        expect(a_request(:post, shopify_url).with { |request| request.body.include?("metaobjectCreate") }).to have_been_made.once
      end
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "is an answer without an ID" do
      shop.respond("CreateEntry", shopify_ok({ "metaobjectCreate" => { "metaobject" => nil, "userErrors" => [] } }))

      expect(give_entry).to have_attributes(status: "unknown", detail: "The shop accepted the request and did not say which entry it created. Look in Shopify (Content, Metaobjects) whether the entry is there.")
      expect(franchise.reload.shopify_metaobject_id).to be_nil
    end

    it "is a read-back that fails: the franchise is linked to the entry the shop named" do
      shop.respond("PushEntry", status: 500, body: "")

      result = give_entry

      expect(result.status).to eq("unknown")
      expect(result.detail).to eq("The shop accepted the entry, and reading it back failed (Shopify answered HTTP 500 (RequestError).). The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).")
      expect(franchise.reload.shopify_metaobject_id).to eq(shop.entries.sole["id"])
      expect(created.size).to eq(1)
    end
  end

  # Reading the shop takes time (review of #115): the franchise is read from
  # the database once more right before the one request, and before a link.
  describe "the franchise, read once more right before the request" do
    before { open_shop }

    def during_the_reading(&change) = shop.on("PushEntries") { change.call }
    def now = Franchise.find(franchise.id)

    it "sends nothing for a franchise that was renamed while the shop was read: the name a person confirmed is not the franchise's any more" do
      during_the_reading { Franchises::Directory.new.rename(now, name: "Sakamoto Days Remix") }

      result = give_entry

      expect(result).to have_attributes(status: "blocked", detail: "The button named \"Sakamoto Days\", and the franchise is called \"Sakamoto Days Remix\" now. Nothing was sent.")
      expect(shopify_operations).to eq(%w[PushScopes PushEntryType PushEntries])
      expect(shop.mutations).to be_empty
      expect(now.shopify_metaobject_id).to be_nil
    end

    # Another process renamed it: nothing cleared the query cache of this job (#178).
    it "sees the new name also with the query cache on" do
      during_the_reading { ActiveRecord::Base.connection.raw_connection.exec("UPDATE franchises SET name = 'Sakamoto Days Remix' WHERE id = #{franchise.id}") }

      expect(ActiveRecord::Base.cache { give_entry }).to have_attributes(status: "blocked", shopify_metaobject_id: nil)
      expect(shop.mutations).to be_empty
    end

    it "sends nothing for a franchise that was merged into another, given an entry or is no longer confirmed by then" do
      other = create(:franchise, name: "Hitman Stories", status: "confirmed")
      { -> { Franchise.where(id: franchise.id).update_all(shopify_metaobject_id: "gid://shopify/Metaobject/9") } => "\"Sakamoto Days\" has its entry in the shop already. Nothing was sent.",
        -> { Franchise.where(id: franchise.id).update_all(shopify_metaobject_id: nil, status: "proposed") } => "\"Sakamoto Days\" is not confirmed. Nothing was sent.",
        -> { Franchises::Directory.new.merge(now, into: other) } => "\"Sakamoto Days\" is no longer in the list of franchises: it was merged into another one. Nothing was sent." }.each do |change, detail|
        Franchise.where(id: franchise.id).update_all(shopify_metaobject_id: nil, status: "confirmed")
        during_the_reading(&change)

        expect(give_entry).to have_attributes(status: "blocked", detail: detail)
      end
      expect(shop.mutations).to be_empty
      expect(shop.entries).to be_empty
    end

    it "links nothing either for a franchise that changed while the shop was read" do
      shop.add_entry("franchise", "Sakamoto Days")
      during_the_reading { Franchises::Directory.new.rename(now, name: "Sakamoto Days Remix") }

      expect(give_entry).to have_attributes(status: "blocked", shopify_metaobject_id: nil)
      expect(now.shopify_metaobject_id).to be_nil
    end

    it "takes the name the button named: a franchise called something else by now gets no request at all" do
      result = described_class.new(client: shopify_client(allow_mutations: true)).call(franchise, name: "Sakamoto Day")

      expect(result).to have_attributes(status: "blocked", detail: "The button named \"Sakamoto Day\", and the franchise is called \"Sakamoto Days\" now. Nothing was sent.")
      expect(shopify_requests).to be_empty
    end
  end

  # What the review's mutations of the link and the read-back survived.
  describe "what a link and a read-back rest on" do
    before { open_shop }

    it "links no entry whose ID is not an entry's: the shop's answer is not taken on trust" do
      shop.respond("PushEntries", shopify_ok({ "metaobjects" => ShopifyHelpers.page([ { "id" => "gid://shopify/Product/5", "handle" => "sakamoto-days", "displayName" => "Sakamoto Days" } ]) }))

      result = give_entry

      expect(result).to have_attributes(status: "blocked", detail: "The shop named the entry \"Sakamoto Days\" in a way the app does not understand. Nothing was sent.", shopify_metaobject_id: nil)
      expect(franchise.reload.shopify_metaobject_id).to be_nil
      expect(ShopReference.where(shop_id: "gid://shopify/Product/5")).to be_empty
      expect(shop.mutations).to be_empty
    end

    it "is \"created\" only where the shop shows the entry as one of its franchises: another kind of entry under that ID is not known" do
      shop.on("CreateEntry") { shop.entries.last["type"] = "studio" }

      result = give_entry

      expect(result.status).to eq("unknown")
      expect(statuses(result).last).to eq(%w[read_back failed])
    end

    it "keeps the row the stored references have of an entry it links, and adds none beside it" do
      entry = shop.add_entry("franchise", "SAKAMOTO DAYS")
      stored = ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: entry["id"], handle: "sakamoto-days", name: "SAKAMOTO DAYS",
                                     name_key: Shopify::References.key("SAKAMOTO DAYS"), data: { "category" => "Anime and Manga" }, read_at: 1.hour.ago)

      expect(give_entry).to have_attributes(status: "linked", shopify_metaobject_id: entry["id"])

      expect(ShopReference.where(shop_id: entry["id"]).sole).to have_attributes(id: stored.id, data: { "category" => "Anime and Manga" }, read_at: stored.reload.read_at)
    end

    it "marks the row it adds: created by the app, or found in the shop" do
      give_entry
      expect(ShopReference.find_by!(shop_id: franchise.reload.shopify_metaobject_id).data).to eq("created_by_import" => true)

      other = create(:franchise, name: "Kaiju No. 8", status: "confirmed")
      found = shop.add_entry("franchise", "Kaiju No. 8")
      described_class.new(client: shopify_client(allow_mutations: true)).call(other)
      expect(ShopReference.find_by!(shop_id: found["id"]).data).to eq("created_by_import" => false)
    end

    it "remembers the shop's spelling of an entry it links as a spelling of the franchise" do
      directory = Franchises::Directory.new
      # The official name as a person set it on the row before this build: no spelling of it is kept yet.
      other = create(:franchise, name: "Tensura", status: "confirmed")
      other.update!(official_name: "That Time I Got Reincarnated as a Slime")
      shop.add_entry("franchise", "That time I got reincarnated as a SLIME!")
      expect(directory.find("That time I got reincarnated as a SLIME!")).to be_nil
      expect(described_class.new(client: shopify_client(allow_mutations: true)).call(other).status).to eq("linked")
      expect(other.aliases.reload.map(&:name)).to include("That time I got reincarnated as a SLIME!")
    end
  end

  it "sends no other mutation than the creation of an entry, whatever comes of it" do
    source = Rails.root.join("app/services/franchises/shop_entry.rb").read

    expect(source.scan(/Mutations::([A-Z_]+)/).flatten.uniq).to eq(%w[GRANTED_SCOPES ENTRY_TYPE CREATE_ENTRY ENTRY])
    expect(source.scan("Mutations::CREATE_ENTRY").size).to eq(1)
    expect([ Shopify::Mutations::GRANTED_SCOPES, Shopify::Mutations::ENTRY_TYPE, Shopify::Mutations::ENTRIES, Shopify::Mutations::ENTRY ]).to all(satisfy { |document| Shopify::Document.read_only?(document) })
    expect(Shopify::Document.operations(Shopify::Mutations::CREATE_ENTRY)).to eq(%w[mutation])
    expect(Shopify::Mutations::CREATE_ENTRY).to include("metaobjectCreate")
    # Nothing here sends again: the one loop is over the pages of the reading (Shopify::EntryReading), which sends the one query.
    reading = Rails.root.join("app/services/shopify/entry_reading.rb").read
    expect(reading.scan(/Mutations::([A-Z_]+)/).flatten).to eq(%w[ENTRIES])
    expect([ source, reading ]).to all(satisfy { |text| !text.match?(/^(?!\s*#).*\b(?:retry|redo|loop|while|until)\b/) })
    expect([ source, reading ].map { |text| text.scan(/\.times\b|\.each\b/) }).to eq([ [], %w[.times] ])
  end
end
