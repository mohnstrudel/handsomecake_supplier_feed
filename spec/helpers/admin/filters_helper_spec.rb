require "rails_helper"

# The tabs, the chips, "Clear all" and the switch of the two product lists
# (#77, PR 3; owner, decisions W and X). Every address is the page's own
# query without the page number, and changes exactly what it says.
RSpec.describe Admin::FiltersHelper, type: :helper do
  def fragment(html) = Nokogiri::HTML5.fragment(html)
  def query(href) = Rack::Utils.parse_nested_query(URI(href).query.to_s)

  def on(path, params = {})
    controller.request.path = path
    allow(controller.request).to receive(:query_parameters).and_return(params.stringify_keys.with_indifferent_access)
  end

  describe "#filter_tabs" do
    let(:labels) { { "new" => "Taken in", "review" => "Review", "ready" => "Ready" } }

    def tabs(current: nil)
      fragment(helper.filter_tabs({ "review" => 3, "ready" => 1_204 }, 1_210, param: "state", labels: labels, current: current, label: "State")).css("nav.tabs a")
    end

    it "lists All and each status with its number, the current one marked, each leaving the frame" do
      on("/admin/imports", state: "review", q: "reze", page: "4")
      links = tabs(current: "review")

      expect(fragment(helper.filter_tabs({}, 0, param: "state", labels: labels, current: nil, label: "State")).at_css("nav")["aria-label"]).to eq("State")
      expect(links.map { |link| link.text.squish }).to eq([ "All 1,210", "Taken in 0", "Review 3", "Ready 1,204" ])
      expect(links.map { |link| link["aria-current"] }).to eq([ nil, nil, "true", nil ])
      expect(links.map { |link| link["data-turbo-frame"] }.uniq).to eq([ "_top" ])
      expect(links.map { |link| link.at_css(".tab-count").text }).to eq([ "1,210", "0", "3", "1,204" ])
      expect(links.first(2).map { |link| link["class"] }).to eq(%w[tab tab])
    end

    it "keeps every other filter and drops the page; All drops the status" do
      on("/admin/imports", state: "review", q: "reze", shop: "no", page: "4")
      links = tabs(current: "review")

      expect(links.map { |link| URI(link["href"]).path }.uniq).to eq([ "/admin/imports" ])
      expect(query(links[0]["href"])).to eq("q" => "reze", "shop" => "no")
      expect(query(links[1]["href"])).to eq("q" => "reze", "shop" => "no", "state" => "new")
      expect(query(links[3]["href"])).to eq("q" => "reze", "shop" => "no", "state" => "ready")
    end

    it "marks All where no status is set" do
      on("/admin/imports")

      expect(tabs.map { |link| link["aria-current"] }).to eq([ "true", nil, nil, nil ])
      expect(tabs.first["href"]).to eq("/admin/imports")
    end
  end

  describe "#filter_chips" do
    let(:words) { { "q" => [ "Search", nil ], "hold" => [ "Hold", { "paused" => "Paused" } ], "draft" => [ "Stage 2", { "would_create" => "would be created" } ] } }

    it "shows one chip per filter that is set, whose address drops exactly that filter and the page" do
      on("/admin/imports", q: "reze", hold: "paused", draft: "would_create", state: "ready", page: "2")
      chips = fragment(helper.filter_chips({ "q" => "reze", "hold" => "paused", "draft" => "would_create" }, words)).css("a.chip")

      expect(chips.map { |chip| chip.text.squish }).to eq([ "Remove filter Search: reze", "Remove filter Hold: Paused", "Remove filter Stage 2: would be created" ])
      expect(chips.map { |chip| chip.at_css(".sr-only").text }.uniq).to eq([ "Remove filter " ])
      expect(chips.map { |chip| chip["id"] }).to eq(%w[q-filter hold-filter draft-filter])
      expect(chips.map { |chip| query(chip["href"]) }).to eq([
        { "hold" => "paused", "draft" => "would_create", "state" => "ready" },
        { "q" => "reze", "draft" => "would_create", "state" => "ready" },
        { "q" => "reze", "hold" => "paused", "state" => "ready" }
      ])
      expect(chips.map { |chip| chip["data-turbo-frame"] }.uniq).to eq([ "_top" ])
      expect(chips.map { |chip| chip.css("svg[aria-hidden='true']").size }.uniq).to eq([ 1 ])
    end

    it "escapes the search text, and shortens a long one with the whole as its title" do
      search = %(<script>alert("x")</script> and a very long rest of the words)
      on("/admin/imports", q: search)
      html = helper.filter_chips({ "q" => search }, words)
      chip = fragment(html).at_css("a.chip")

      expect(html).not_to include("<script>")
      expect(chip.text.squish).to eq("Remove filter Search: #{search.truncate(40)}")
      expect(chip["title"]).to eq("Search: #{search}")
      expect(query(chip["href"])).to eq({})
      expect(chip["href"]).to eq("/admin/imports")
    end

    it "is empty where no filter is set" do
      on("/admin/imports")

      expect(helper.filter_chips({}, words)).to eq("")
    end
  end

  describe "#clear_all" do
    it "leads to the list without any parameter, out of the frame" do
      on("/admin/products", q: "reze", flag: "delisted", sort: "title", page: "3")
      link = fragment(helper.clear_all).at_css("a")

      expect([ link.text, link["href"], link["data-turbo-frame"] ]).to eq([ "Clear all", "/admin/products", "_top" ])
    end
  end

  describe "#list_switch" do
    it "carries the search and in the shop yes or no to the other list, and marks the current one" do
      switch = fragment(helper.list_switch(:catalog, { "q" => "reze", "shop" => "yes" })).at_css("nav.segmented")
      links = switch.css("a.segmented-item")

      expect(switch["aria-label"]).to eq("Product lists")
      expect(links.map(&:text)).to eq([ "Shop import", "Supplier catalog" ])
      expect(links.map { |link| link["aria-current"] }).to eq([ nil, "true" ])
      expect(links.map { |link| [ URI(link["href"]).path, query(link["href"]) ] }).to eq([
        [ "/admin/imports", { "q" => "reze", "shop" => "yes" } ], [ "/admin/products", { "q" => "reze", "shop" => "yes" } ]
      ])
      expect(fragment(helper.list_switch(:imports, {})).css("a").map { |link| link["href"] }).to eq([ "/admin/imports", "/admin/products" ])
      expect { helper.list_switch(:dashboard, {}) }.to raise_error(ArgumentError)
    end

    it "takes from each reader what the other list knows alike, and nothing else" do
      expect(Admin::CatalogList.new({ "q" => "reze", "shop" => "yes", "status" => "complete", "flag" => "delisted", "sort" => "title" }).compatible)
        .to eq("q" => "reze", "shop" => "yes")
      expect(Admin::ImportList.new({ "q" => "reze", "shop" => "open", "state" => "ready", "hold" => "paused" }).compatible).to eq("q" => "reze")
    end
  end

  describe "#query_address" do
    it "is built from the path and the query: no parameter names a host, a controller or an action" do
      on("/admin/products", host: "evil.example", controller: "admin/sessions", action: "destroy", only_path: "false", page: "2")

      address = helper.query_address(sort: "title")
      expect(address).to start_with("/admin/products?")
      expect(query(address)).to eq("host" => "evil.example", "controller" => "admin/sessions", "action" => "destroy", "only_path" => "false", "sort" => "title")
    end

    # An empty field of a form that was sent (q=, hold=) is no filter, and no address carries it on.
    it "drops a blank value, the request's and a change's, also on the page links of a list without a reader" do
      on("/admin/sync_runs", q: "", status: "failed", supplier: "", page: "2")

      expect(query(helper.query_address(sort: "title"))).to eq("status" => "failed", "sort" => "title")
      expect(helper.query_address(status: "")).to eq("/admin/sync_runs")

      assign(:pagination, { page: 2, pages: 3, total: 70, per_page: 30 })
      links = fragment(helper.render("admin/shared/pagination")).css("a")
      expect(links.map { |link| query(link["href"]) }).to eq([ { "status" => "failed", "page" => "1" }, { "status" => "failed", "page" => "3" } ])
    end
  end
end
