require "rails_helper"

# A catalogue that changes while two walks read it (#114, part 2, and its
# review): between any two requests, and in the hour between two slices,
# listings are published at the top, removed anywhere, or both. The supplier
# is WebMock over a list this spec keeps, so every page goes through the real
# client and the real parser.
#
# What it shows, for every listing there ever was:
#   * "not on the catalogue" is never said of a listing the catalogue shows,
#     with what the caller knows of it or without;
#   * it is said of every listing that was known before the two walks and
#     removed before them: the rule is not silent;
#   * a complete walk saw every listing that was on the catalogue from the
#     walk's start to its end, where listings appear at the top.
#
# Each run is one seed. WALK_SIMULATION_RUNS=<n> makes more of them per kind
# of change than the suite's few, and prints what they came to.
RSpec.describe "A catalogue that changes during two walks" do
  more = ENV["WALK_SIMULATION_RUNS"].present?
  runs = Integer(ENV.fetch("WALK_SIMULATION_RUNS", 2))
  tally = Hash.new(0)
  per_page = 5
  # The chance of each change before a request.
  kinds = {
    "listings are published" => { arrival: 0.08, removal: 0.0, late: 0.0 },
    "listings are removed" => { arrival: 0.0, removal: 0.2, late: 0.0 },
    "listings are published and removed" => { arrival: 0.06, removal: 0.2, late: 0.0 },
    # A listing the supplier began long ago and publishes now stands among
    # the older ones, by its ID.
    "listings are published, removed, and published late with an early ID" => { arrival: 0.06, removal: 0.2, late: 0.05 }
  }

  let!(:supplier) { create(:fnc_supplier) }
  let(:t0) { Time.utc(2026, 12, 23, 10, 1) }
  let(:long_ago) { t0 - 100.days }

  around { |example| travel_to(t0) { example.run } }

  after(:all) do
    puts "\nsimulation: #{tally.map { |name, number| "#{name} #{number}" }.join(', ')}" if more
  end

  before do
    stub_fnc_robots
    # Even IDs are on the catalogue; the odd ones between them are begun and
    # not published. Twenty more were removed the day before.
    @listed = (1000..1398).step(2).to_a.reverse
    @unpublished = (1001..1397).step(2).to_a
    @published = @listed.index_with { long_ago }
    @removed = {}
    (900..919).each do |id|
      @published[id] = long_ago
      @removed[id] = t0 - 1.day
    end
    @next_id = 2000
  end

  define_method(:serve_catalogue) do |chances, random|
    stub_request(:get, %r{\Ahttps://www\.fanaticanimestore\.com/shop-all/}).to_return do |request|
      walk_clock_advance(30)
      change(chances, random)
      number = (request.uri.query_values || {}).fetch("page", "1").to_i
      cards = @listed[(number - 1) * per_page, per_page] || []
      first = ((number - 1) * per_page) + 1
      html = walk_page_html(
        cards, next_page: (fnc_catalog_url(number + 1) if number * per_page < @listed.size),
               count: ("Showing #{first} to #{first + cards.size - 1} of #{@listed.size}" if cards.any?)
      )
      { status: 200, body: html, headers: { "Content-Type" => "text/html; charset=UTF-8" } }
    end
  end

  def remove(random) = (@removed[@listed.delete_at(random.rand(@listed.size))] = walk_clock.call if @listed.size > 20)

  def publish
    @listed.unshift(@next_id += 1)
    @published[@next_id] = walk_clock.call
  end

  def publish_late(random)
    return if @unpublished.empty?

    id = @unpublished.delete_at(random.rand(@unpublished.size))
    @listed.insert(@listed.index { |listed| listed < id } || @listed.size, id)
    @published[id] = walk_clock.call
  end

  # What may happen before a request.
  def change(chances, random)
    remove(random) if random.rand < chances[:removal]
    publish if random.rand < chances[:arrival]
    publish_late(random) if random.rand < chances[:late]
  end

  # What may happen in the hour between two slices: up to sixteen listings
  # removed, more than three pages show, and up to two published.
  def between_slices(chances, random)
    random.rand(17).times { remove(random) } if chances[:removal].positive?
    random.rand(3).times { publish } if chances[:arrival].positive?
    publish_late(random) if random.rand < chances[:late]
  end

  # One walk, slice by slice, an hour apart, with changes in between; nil
  # where it did not become complete.
  def walk!(chances, random)
    walk = CatalogWalk.start!(supplier, by: "spec", now: walk_clock.call)
    30.times do
      Synchronization::CatalogueWalk.new(supplier, walk, clock: walk_clock).call
      break unless walk.reload.open?

      walk_clock_advance(3600 - (@walk_elapsed.to_i % 3600))
      between_slices(chances, random)
    end
    walk.stop!(by: "spec", now: walk_clock.call) if walk.unfinished?
    walk.complete? ? walk : nil
  end

  def on_the_catalogue_throughout(walk)
    @published.select { |id, at| at < walk.started_at && (@removed[id].nil? || @removed[id] > walk.completed_at) }.keys
  end

  kinds.each do |kind, chances|
    runs.times do |seed|
      it "calls nothing absent that the catalogue shows while #{kind} (seed #{seed})" do
        random = Random.new(seed)
        serve_catalogue(chances, random)

        complete = []
        8.times do
          walk = walk!(chances, random)
          next if walk.nil?

          complete << walk
          if chances[:late].zero?
            seen = CatalogCard.seen_by(walk).pluck(:external_id).map(&:to_i)
            expect(on_the_catalogue_throughout(walk) - seen).to eq([]), "walk #{complete.size} missed listings that were on the catalogue all along"
          end
          break if complete.size == 2

          walk_clock_advance(3600)
        end
        expect(complete.size).to eq(2)
        # After both walks: more is published and removed.
        walk_clock_advance(3600)
        6.times { between_slices(chances.merge(arrival: 1), random) }

        now = walk_clock.call
        basis = CatalogWalk.absence_basis(supplier, now: now)
        expect(basis).to eq(complete.first)
        answers = @published.to_h do |id, at|
          [ id, [ CatalogCard.absent?(supplier, id, known_since: at, now: now), CatalogCard.absent?(supplier, id, now: now) ] ]
        end

        wrongly = answers.select { |id, said| said.include?(true) && @listed.include?(id) }.keys
        expect(wrongly).to eq([]), "called absent although the catalogue shows them: #{wrongly.inspect}"
        gone_before = @published.select { |id, at| at < basis.started_at && @removed[id] && @removed[id] < basis.started_at }.keys
        expect(gone_before).not_to be_empty
        expect(gone_before.reject { |id| answers.fetch(id).first == true }).to eq([])
        # Without a card and without what the caller knows, nothing is said.
        without_a_card = @published.keys - CatalogCard.pluck(:external_id).map(&:to_i)
        expect(without_a_card.map { |id| answers.fetch(id).last }.uniq - [ nil ]).to eq([])

        tally["runs"] += 1
        tally["walks"] += CatalogWalk.count
        tally["pages read"] += CatalogWalk.sum(:pages_read)
        tally["from the first page again"] += CatalogWalk.sum(:restarts)
        tally["listings published meanwhile"] += @published.count { |_, at| at > t0 }
        tally["removed meanwhile"] += @removed.count { |_, at| at > t0 }
        tally["listings asked about"] += answers.size
        tally["called absent"] += answers.count { |_, said| said.first == true }
        tally["of them on the catalogue"] += wrongly.size
      end
    end
  end
end
