require "rails_helper"

# The list of Shop import as its filters leave it (#77, PR 3): the rows, the
# numbers on the tabs and the filters that are set come from one object, so
# that a tab never counts what a click on it would not list.
RSpec.describe Admin::ImportList do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  around { |example| travel_to(now) { example.run } }

  def list(params = {}) = described_class.new(params)
  def ids(params = {}) = list(params).scope.map(&:id)

  # shop_in_every_state, with a held product, a search term, a SKU and a successor proposal.
  def world
    @world ||= shop_in_every_state(now: now).tap do |world|
      world[:paused] = create(:prepared_product, supplier_product: create(:product, :published), state: "review", hold: "paused", title: "Elden Ring - Messmer")
      world[:fresh].update!(title: "Chainsaw Man - Reze")
      create(:prepared_variant, prepared_product: world[:ready_new], sku: "SKU-REZE-REG")
      SuccessorCandidate.create!(prepared_product: world[:created], successor: world[:ready_new])
    end
  end

  def named(*names) = world.values_at(*names).map(&:id)

  it "leaves what each filter alone leaves, newest change first" do
    world
    world[:fresh].touch(time: now + 1.minute)

    expect(ids.first).to eq(world[:fresh].id)
    expect(ids.size).to eq(PreparedProduct.count)
    expect(ids("state" => "failed")).to eq(named(:failing))
    expect(ids("hold" => "paused")).to eq(named(:paused))
    expect(ids("q" => "reze")).to contain_exactly(*named(:fresh, :ready_new))
    expect(ids("q" => world[:waiting].import_key)).to eq(named(:waiting))
    expect(ids("successor" => "proposed")).to contain_exactly(*named(:created, :ready_new))
    expect(ids("shop" => "open")).to contain_exactly(*named(:reviewed, :blocked_now, :refused))
    expect(ids("shop" => "no")).to contain_exactly(*named(:fresh, :waiting, :failing, :ready_new, :ready_blocked, :excluded_alone, :paused))
  end

  # Products prepared in one run share their time of change; the higher ID first, so that a page break between
  # them neither repeats nor drops a row.
  it "orders products changed at the same time by their ID, the newer first" do
    older, newer, newest = Array.new(3) { create(:prepared_product, supplier_product: create(:product, :published), state: "ready") }
    [ newest, older, newer ].each { |prepared| prepared.update_columns(updated_at: now - 1.hour) }

    expect(ids).to eq([ newest.id, newer.id, older.id ])
    expect(ids("state" => "ready")).to eq([ newest.id, newer.id, older.id ])
  end

  # #158: of what is not in the shop, what goes on by itself and what waits for a person.
  it "lists the products whose row says Planned or Ready, waits for you, within the other filters" do
    world
    going = ready_unlinked("Reze goes on")
    stuck = ready_unlinked("Reze is stuck").tap { |prepared| read_by_run(prepared, blocked: "sku_in_shop") }
    # The two ready ones of the world: no dry run that says anything, and one that found something in the way.
    waiting = [ stuck.id, *named(:ready_new, :ready_blocked) ]

    while_creating_drafts do
      expect(ids("shop" => "planned")).to eq([ going.id ])
      expect(ids("shop" => "waits")).to match_array(waiting)
      expect(ids("shop" => "waits", "q" => "reze is")).to eq([ stuck.id ])
      expect(ids("shop" => "planned", "state" => "review")).to eq([])
      expect(list("shop" => "waits").state_counts).to eq("ready" => 3)
    end
    expect(ids("shop" => "planned")).to eq([])
    expect(ids("shop" => "waits")).to match_array([ going.id, *waiting ])
  end

  it "has words for every value of the filter by the shop, and hands the catalog those it knows" do
    expect(described_class::SHOP_WORDS.keys).to match_array(described_class::SHOP)
    expect(described_class::COMPATIBLE_SHOP).to match_array(described_class::SHOP & Admin::CatalogList::SHOP)
    described_class::COMPATIBLE_SHOP.each { |value| expect(list("shop" => value).compatible).to eq("shop" => value) }
  end

  # #171
  it "lists what the shop no longer has apart from what is in it and what is not" do
    world
    gone = in_the_shop(:missing)
    excluded = in_the_shop(:missing, state: "excluded")

    expect(ids("shop" => "gone")).to eq([ gone.id ])
    expect(ids("shop" => "yes") & [ gone.id, excluded.id ]).to eq([])
    expect(ids("shop" => "open")).not_to include(gone.id, excluded.id)
    expect(ids("shop" => "no") & [ gone.id, excluded.id ]).to eq([ excluded.id ])
    expect(%w[yes gone no].sum { |value| list("shop" => value).total }).to eq(list.total)
  end

  it "combines two filters" do
    world

    expect(ids("shop" => "open", "state" => "ready")).to eq(named(:blocked_now))
    expect(ids("shop" => "no", "q" => "reze")).to contain_exactly(*named(:fresh, :ready_new))
    expect(ids("successor" => "proposed", "state" => "ready")).to contain_exactly(*named(:created, :ready_new))
    expect(ids("hold" => "paused", "shop" => "yes")).to be_empty
  end

  it "takes the scheduled run's filters from its checks, asked once for the rows and the counts" do
    world
    checks = {
      "draft" => [ Imports::Automation::DraftCheck, "would_create", named(:ready_new) ],
      "stock" => [ Imports::Automation::MaintenanceCheck, "lowers", named(:created) ],
      "activation" => [ Imports::Automation::ActivationCheck, "would_activate", named(:created, :blocked_now) ]
    }

    checks.each do |name, (check, value, expected)|
      instance = instance_double(check, ids_with: expected)
      allow(check).to receive(:new).and_return(instance)
      filtered = list(name => value)

      expect(filtered.scope.map(&:id)).to match_array(expected), name
      expect(filtered.state_counts.values.sum).to eq(expected.size), name
      expect(filtered.active).to eq(name => value)
      expect(check).to have_received(:new).once
      expect(instance).to have_received(:ids_with).with(value).once
    end
  end

  # The one filter value the dashboard added (#111): what is on offer though the supplier no longer delivers.
  it "lists what is still on offer though the supplier no longer delivers, and says so on the chip" do
    offered = stocked_product(managed: true, origin: "created", listing: { availability: "out_of_stock" })
    started_with(offered.shop_variants.sole)
    shop_stated(offered.shop_variants.sole, 1)
    create(:prepared_product)

    filtered = list("stock" => "to_zero")

    expect(filtered.scope.map(&:id)).to eq([ offered.id ])
    expect(filtered.state_counts.values.sum).to eq(1)
    expect(filtered.active).to eq("stock" => "to_zero")
    expect(filtered.first(3)).to eq([ offered ])
    expect(list("stock" => "zero").active).to eq({})
  end

  # Owner, decision W: the number on a tab is what a click on it lists.
  it "counts on every tab what a click on it lists, under every other filter that is set" do
    world
    [ {}, { "q" => "reze" }, { "shop" => "open" }, { "shop" => "waits" }, { "shop" => "no", "q" => "reze" }, { "hold" => "paused" }, { "successor" => "proposed" },
      { "shop" => "yes", "state" => "review" } ].each do |params|
      counts = list(params).state_counts

      PreparedProduct::STATES.each do |state|
        expect(counts.fetch(state, 0)).to eq(list(params.merge("state" => state)).scope.size), "#{params} #{state}"
      end
      expect(list(params).total).to eq(list(params.except("state")).scope.size), params.to_s
    end
  end

  it "counts as the dashboard does where no filter is set" do
    world

    expect(list.state_counts).to eq(Admin::ShopNumbers.new.states)
    expect(list.total).to eq(Admin::ShopNumbers.new.prepared)
    expect(list.hold_counts).to eq("paused" => 1)
  end

  # Owner, 2026-12-30 (#180): what the shop sells needs no review any more.
  describe "the tab Review" do
    # A product in review whose pushes read these statuses in the shop, the latest last.
    def in_review(*statuses, gid: "gid://shopify/Product/#{9000 + PreparedProduct.count}")
      create(:prepared_product, supplier_product: create(:product, :published), state: "review").tap do |prepared|
        prepared.create_shop_product!(shopify_product_id: gid, origin: "created", linked_by: "owner@example.com") if statuses.any?
        statuses.each do |status|
          missing = { problems: [ { "code" => ShopPush::MISSING } ] } if status.nil?
          prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: "owner@example.com", shopify_product_id: gid, product_status: status, **missing.to_h)
        end
      end
    end

    it "leaves out what is active in the shop when a push last looked, and nothing else; All has it" do
      active = [ in_review("ACTIVE"), in_review("DRAFT", "ACTIVE") ]
      waits = [ in_review, in_review("DRAFT"), in_review("ACTIVE", "ARCHIVED"), in_review("ACTIVE", nil) ]
      # The push read another product than the one it is linked to now.
      waits << in_review("ACTIVE").tap { |prepared| prepared.shop_product.update!(shopify_product_id: "gid://shopify/Product/8999") }
      failed = create(:prepared_product, state: "failed")

      expect(ids("state" => "review")).to match_array(waits.map(&:id))
      expect(ids).to match_array((active + waits + [ failed ]).map(&:id))
      expect(list.state_counts).to eq("review" => 5, "failed" => 1)
      expect(list.total).to eq(8)
      expect(list("shop" => "yes").state_counts).to eq("review" => 3)
      expect(Admin::ShopNumbers.new).to have_attributes(review: 5, prepared: 8)
      expect(Admin::AttentionNames.new.of(:review).map(&:id)).to all(be_in(waits.map(&:id)))
      expect(active.map { |prepared| prepared.reload.state }).to eq(%w[review review])
    end

    it "keeps a product of another state on its tab, active or not" do
      ready = in_review("ACTIVE").tap { |prepared| prepared.update!(state: "ready") }

      expect(ids("state" => "ready")).to eq([ ready.id ])
      expect(list.state_counts).to eq("ready" => 1)
    end
  end

  it "takes an array, a hash, an unknown value and an empty search as absent" do
    world
    every = ids

    [ { "state" => [ "ready" ] }, { "hold" => { "x" => "paused" } }, { "shop" => "maybe" }, { "successor" => "yes" }, { "draft" => "anything" },
      { "stock" => [ "lowers" ] }, { "activation" => "" }, { "q" => [ "reze" ] }, { "q" => "  " }, { "state" => "Ready" } ].each do |params|
      expect(ids(params)).to match_array(every), params.to_s
      expect(list(params).active).to eq({})
      expect(list(params)).not_to be_filtered
    end
    expect(list(q: " reze ").q).to eq("reze")
  end

  it "says which filters are set, in a fixed order, and what the supplier catalog takes over" do
    filtered = list("shop" => "no", "q" => "reze", "state" => "ready", "hold" => "paused", "successor" => "proposed", "page" => "2")

    expect(filtered.active).to eq("q" => "reze", "hold" => "paused", "successor" => "proposed", "shop" => "no")
    expect(filtered.active.keys).to eq(%w[q hold successor shop])
    expect(filtered).to be_filtered
    expect(filtered.compatible).to eq("q" => "reze", "shop" => "no")
    expect(list("shop" => "open", "q" => "reze").compatible).to eq("q" => "reze")
    expect(list("shop" => "yes").compatible).to eq("shop" => "yes")
    expect(list("state" => "ready").compatible).to eq({})
    expect(list("state" => "ready")).to be_filtered
  end

  it "gives the address of what it took, without a value it ignored" do
    expect(list("q" => " reze ", "state" => "ready", "shop" => "maybe", "hold" => "paused", "page" => "2", "controller" => "x").query)
      .to eq("q" => "reze", "hold" => "paused", "state" => "ready")
    expect(list.query).to eq({})
  end

  describe "#step_notes" do
    def step(prepared, name, status, reason = nil)
      prepared.steps.create!(name: name, status: status, blocked_reason: reason, input_fingerprint: "x")
    end

    it "names the first step that failed, before any that waits, in the order of the pipeline" do
      failing = create(:prepared_product, state: "failed")
      step(failing, "copy", "failed")
      step(failing, "franchise", "failed")
      step(failing, "image_review", "blocked", "ai_disabled")
      waiting = create(:prepared_product, state: "waiting")
      step(waiting, "analysis", "blocked", "ai_budget")
      step(waiting, "image_review", "blocked", "ai_disabled")
      step(waiting, "variants", "succeeded")
      done = create(:prepared_product, state: "ready")
      step(done, "variants", "succeeded")

      notes = list.step_notes([ failing.id, waiting.id, done.id ])

      expect(notes.keys).to contain_exactly(failing.id, waiting.id)
      expect(notes[failing.id]).to have_attributes(step: "franchise", status: "failed", blocked_reason: nil, failed?: true)
      expect(notes[waiting.id]).to have_attributes(step: "image_review", status: "blocked", blocked_reason: "ai_disabled", failed?: false)
    end

    it "reads a page in one query, and none for an empty one" do
      products = create_list(:prepared_product, 4, state: "failed").each { |prepared| step(prepared, "variants", "failed") }

      expect(count_queries { list.step_notes(products.map(&:id)) }).to eq(1)
      expect(count_queries { expect(list.step_notes([])).to eq({}) }).to eq(0)
    end
  end

  it "reads the rows and the counts with the same number of queries, whatever the number of rows" do
    world
    queries = ->(params) { count_queries { filtered = list(params); filtered.scope.to_a; filtered.state_counts; filtered.hold_counts } }
    plain = queries.call({})
    searched = queries.call("q" => "reze")

    create_list(:prepared_product, 5, state: "ready", title: "Reze again", franchise: world[:created].franchise)

    expect(queries.call({})).to eq(plain)
    expect(queries.call("q" => "reze")).to eq(searched)
  end
end
