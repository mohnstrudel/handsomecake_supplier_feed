require "rails_helper"

RSpec.describe Admin::UiHelper, type: :helper do
  describe "#external_link" do
    it "links to an https URL in a new tab without handing over the opener" do
      html = helper.external_link("Open supplier page", "https://www.fanaticanimestore.com/pre-order-x/", class: "button")
      link = Nokogiri::HTML5.fragment(html).at_css("a")

      expect(link["href"]).to eq("https://www.fanaticanimestore.com/pre-order-x/")
      expect(link["target"]).to eq("_blank")
      expect(link["rel"]).to eq("noopener noreferrer")
      expect(link["class"]).to eq("button")
    end

    it "renders plain text instead of a link for any other scheme" do
      [ "javascript:alert(1)", "data:text/html,<script>alert(1)</script>", "/admin/logout", "", nil,
        "https://www.fanaticanimestore.com/x/\njavascript:alert(1)" ].each do |url|
        fragment = Nokogiri::HTML5.fragment(helper.external_link("Open", url))

        expect(fragment.css("a")).to be_empty, "expected #{url.inspect} not to become a link"
        expect(fragment.text).to eq("Open")
      end
    end

    it "escapes the label" do
      html = helper.external_link("<script>alert(1)</script>", "https://example.com/")

      expect(html).not_to include("<script>")
    end
  end

  describe "#badge" do
    def badge(...) = Nokogiri::HTML5.fragment(helper.badge(...)).at_css("span")

    it "gives every status its tone, as a class of the stylesheet" do
      classes = described_class::STATUS_TONES.to_h { |status, tone| [ status, [ tone, badge(status)["class"] ] ] }

      classes.each do |status, (tone, written)|
        expect(written).to eq("badge #{described_class::TONES.fetch(tone)}"), "#{status} is #{written}"
      end
      expect(badge("succeeded")["class"]).to eq("badge badge-success")
      expect(badge("review")["class"]).to eq("badge badge-review")
      expect(badge("failed")["class"]).to eq("badge badge-error")
      expect(badge("running")["class"]).to eq("badge badge-info")
      expect(badge("skipped")["class"]).to eq("badge badge-neutral")
    end

    it "is neutral for a status it does not know, and takes the tone it is told" do
      expect(badge("something_new")["class"]).to eq("badge badge-neutral")
      expect(badge("something_new").text).to eq("something new")
      expect(badge("needs review", :warn)["class"]).to eq("badge badge-review")
      expect(badge("model", :ai)["class"]).to eq("badge badge-ai")
      expect { helper.badge("x", :purple) }.to raise_error(KeyError)
    end

    it "says the status as text, with or without an icon, and the icon is decoration" do
      plain = badge("manual_review")
      with_icon = Nokogiri::HTML5.fragment(helper.badge("ready", icon: "check")).at_css("span")

      expect(plain.text).to eq("manual review")
      expect(plain.css("svg")).to be_empty
      expect(with_icon.text).to eq("ready")
      expect(with_icon.at_css("svg")["aria-hidden"]).to eq("true")
      expect(helper.badge("<b>x</b>")).not_to include("<b>")
    end

    it "names a class the stylesheet has for every tone, and no colour of its own" do
      css = components_code

      described_class::TONES.each_value do |name|
        expect(css).to include(".#{name} {"), "#{name} is in no file of components/"
      end
      expect(described_class::TONES.values.join(" ")).not_to match(/zinc|emerald|amber|rose|sky|bg-|text-/)
    end
  end

  # A day and a time side by side read alike: the server writes a day as local_time_controller.js writes the day of
  # a time (spec/javascript/local_time_controller_source_spec.rb).
  describe "#calendar_day" do
    it "writes a day with two digits, the month's short English name and the year" do
      expect(described_class::DAY).to eq("%d %b %Y")
      expect(helper.calendar_day(Date.new(2026, 12, 3))).to eq("03 Dec 2026")
      expect(helper.calendar_day(Date.new(2026, 5, 19))).to eq("19 May 2026")
      expect(helper.calendar_day(Time.utc(2026, 1, 9, 23, 59))).to eq("09 Jan 2026")
    end
  end

  describe "#timestamp" do
    it "writes UTC for the controller that turns it into the viewer's zone, and nothing for a missing time" do
      time = Nokogiri::HTML.fragment(helper.timestamp(Time.utc(2026, 12, 3, 18, 47, 12))).at_css("time")

      expect(time.text).to eq("2026-12-03 18:47 UTC")
      expect(time.to_h).to include("datetime" => "2026-12-03T18:47:12Z", "title" => "2026-12-03T18:47:12Z", "data-controller" => "local-time")
      expect(helper.timestamp(nil)).to eq("—")
    end
  end

  describe "#initials" do
    it "takes them from the e-mail address the administrator signed in with" do
      expect(helper.initials("anton.kostin@example.com")).to eq("AK")
      expect(helper.initials("owner@example.com")).to eq("OW")
      expect(helper.initials("a@example.com")).to eq("A")
      expect(helper.initials("anna-maria_schmidt.x@example.com")).to eq("AM")
    end

    it "is a question mark without an address, and never markup" do
      expect(helper.initials(nil)).to eq("?")
      expect(helper.initials("")).to eq("?")
      expect(helper.initials("<b>@example.com")).to eq("B")
    end
  end

  describe "#change_summary" do
    it "returns text that is escaped exactly once when rendered" do
      change = build(:product_change, change_type: "price_change", previous_value: { "value" => "300.00" }, new_value: { "value" => "320.00" })

      expect(helper.change_summary(change)).to eq('"300.00" → "320.00"')
      expect(helper.change_summary(change)).not_to be_html_safe
    end
  end

  # The lists of #77, PR 3: a price that is not known in the tokens' colour of an error, and the sort order of the
  # catalog's headings out of the list's frame, since the form outside it holds the order too.
  describe "the prices and the sort links of the lists" do
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

    it "says that a price is unknown in words, in the colour of an error, and never 0" do
      product = build(:product, min_full_price: nil, max_full_price: nil, currency: "USD")

      [ helper.money(nil, "USD"), helper.price_range(product) ].each do |html|
        span = Nokogiri::HTML5.fragment(html).at_css("span")
        expect([ span.text, span["class"] ]).to eq([ "unknown", "text-error-ink" ])
        expect(html).not_to match(palette)
      end
      expect(helper.price_range(build(:product, min_full_price: BigDecimal("609"), max_full_price: BigDecimal("689.5"), currency: "USD"))).to eq("609.00 – 689.50 USD")
      expect(helper.money(BigDecimal("1234.5"), "EUR")).to eq("1,234.50 EUR")
    end

    it "sorts descending first and the other way round on the second click, leaving the frame and dropping the page" do
      controller.request.path = "/admin/products"
      allow(controller.request).to receive(:query_parameters).and_return({ "q" => "reze", "page" => "3", "sort" => "title", "direction" => "desc" }.with_indifferent_access)
      assign(:sort, "title")
      assign(:direction, "desc")

      active = Nokogiri::HTML5.fragment(helper.sort_link("Title", "title")).at_css("a")
      other = Nokogiri::HTML5.fragment(helper.sort_link("Full price", "price")).at_css("a")

      expect([ active.text, other.text ]).to eq([ "Title", "Full price" ])
      # The arrow is decoration: the heading's aria-sort says the order.
      expect([ active, other ].map { |link| link.css("svg[aria-hidden='true']").size }).to eq([ 1, 0 ])
      expect(active.at_css("svg").inner_html).to include(Admin::IconHelper::ICONS.fetch("arrow-down").to_s[/d="([^"]+)"/, 1])
      expect(Rack::Utils.parse_query(URI(active["href"]).query)).to eq("q" => "reze", "sort" => "title", "direction" => "asc")
      expect(Rack::Utils.parse_query(URI(other["href"]).query)).to eq("q" => "reze", "sort" => "price", "direction" => "desc")
      expect([ active, other ].map { |link| link["data-turbo-frame"] }).to eq(%w[_top _top])
      expect(active["class"].split).to include("text-ink")
      expect(other["class"].split).to include("text-muted")
      expect(active["class"] + other["class"]).not_to match(palette)
      expect([ helper.sort_state("title"), helper.sort_state("price") ]).to eq([ "descending", nil ])
    end
  end

  # The parts every page is headed with (#111; docs/design/README.md, "Type" and "Tape").
  describe "the titles" do
    it "sets a page's name large, and a long one, as a supplier's title often is, smaller" do
      expect(helper.page_title_class("Shop import")).to eq("page-title")
      expect(helper.page_title_class("a" * 28)).to eq("page-title")
      expect(helper.page_title_class("a" * 29)).to eq("page-title page-title-long")
      expect(helper.page_title_class(nil)).to eq("page-title")
    end

    it "puts tape on a tile's title while something in it waits for a person, and never otherwise" do
      expect(helper.tape_title(true)).to eq("card-title tape")
      expect(helper.tape_title(true, inside: true)).to eq("card-title tape tape-inside")
      expect(helper.tape_title(false)).to eq("card-title")
      expect(helper.tape_title(false, inside: true)).to eq("card-title p-0")
    end

    it "leads back with a button that names where to" do
      back = Nokogiri::HTML5.fragment(helper.back_link("All runs", "/admin/sync_runs")).at_css("a")

      expect(back.to_h).to include("href" => "/admin/sync_runs", "class" => "btn btn-secondary btn-sm")
      expect(back.text).to eq("All runs")
      expect(back.css("svg[aria-hidden='true']").size).to eq(1)
    end
  end
end
