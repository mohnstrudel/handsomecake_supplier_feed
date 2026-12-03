require "rails_helper"

RSpec.describe Http::RobotsTxt do
  let(:token) { "HandsomeCakeSupplierFeed" }

  def robots(body)
    described_class.parse(body)
  end

  describe "group selection" do
    let(:rules) do
      robots(<<~ROBOTS)
        User-agent: *
        Disallow: /private/

        User-agent: HandsomeCakeSupplierFeed
        Disallow: /feed-only/
      ROBOTS
    end

    it "uses the group that names the crawler's product token" do
      expect(rules.matched_agent(token)).to eq("handsomecakesupplierfeed")
      expect(rules.allowed?("/feed-only/page", token)).to be(false)
    end

    it "does not apply the wildcard group when a specific group matches" do
      expect(rules.allowed?("/private/page", token)).to be(true)
    end

    it "falls back to the wildcard group for other crawlers" do
      expect(rules.matched_agent("OtherBot")).to eq("*")
      expect(rules.allowed?("/private/page", "OtherBot")).to be(false)
      expect(rules.allowed?("/feed-only/page", "OtherBot")).to be(true)
    end

    it "matches the token case-insensitively" do
      expect(rules.allowed?("/feed-only/page", "HANDSOMECAKESUPPLIERFEED")).to be(false)
      expect(robots("USER-AGENT: handsomecakesupplierfeed\nDISALLOW: /x").allowed?("/x", token)).to be(false)
    end

    it "prefers the most specific of several matching groups" do
      rules = robots(<<~ROBOTS)
        User-agent: handsomecake
        Disallow: /short/

        User-agent: handsomecakesupplierfeed
        Disallow: /long/
      ROBOTS

      expect(rules.matched_agent(token)).to eq("handsomecakesupplierfeed")
      expect(rules.allowed?("/long/a", token)).to be(false)
      expect(rules.allowed?("/short/a", token)).to be(true)
    end

    it "applies one group to every user-agent line that precedes its rules" do
      rules = robots(<<~ROBOTS)
        User-agent: FirstBot
        User-agent: HandsomeCakeSupplierFeed
        User-agent: LastBot
        Disallow: /shared/
      ROBOTS

      expect(rules.allowed?("/shared/a", "FirstBot")).to be(false)
      expect(rules.allowed?("/shared/a", token)).to be(false)
      expect(rules.allowed?("/shared/a", "LastBot")).to be(false)
      expect(rules.allowed?("/shared/a", "UnlistedBot")).to be(true)
    end

    it "combines the rules of several groups for the same user agent" do
      rules = robots(<<~ROBOTS)
        User-agent: *
        Disallow: /a/

        User-agent: SomeBot
        Disallow: /

        User-agent: *
        Disallow: /b/
      ROBOTS

      expect(rules.allowed?("/a/1", token)).to be(false)
      expect(rules.allowed?("/b/1", token)).to be(false)
      expect(rules.allowed?("/c/1", token)).to be(true)
    end

    it "allows everything when no group applies to the crawler" do
      rules = robots("User-agent: SomeBot\nDisallow: /\n")

      expect(rules.matched_agent(token)).to be_nil
      expect(rules.allowed?("/anything", token)).to be(true)
    end
  end

  describe "Allow / Disallow precedence" do
    it "applies the longest matching rule" do
      rules = robots(<<~ROBOTS)
        User-agent: *
        Disallow: /shop/
        Allow: /shop/public/
        Disallow: /shop/public/drafts/
      ROBOTS

      expect(rules.allowed?("/shop/item", token)).to be(false)
      expect(rules.allowed?("/shop/public/item", token)).to be(true)
      expect(rules.allowed?("/shop/public/drafts/item", token)).to be(false)
    end

    it "does not depend on the order of the rules" do
      rules = robots(<<~ROBOTS)
        User-agent: *
        Allow: /shop/public/
        Disallow: /shop/
      ROBOTS

      expect(rules.allowed?("/shop/public/item", token)).to be(true)
      expect(rules.allowed?("/shop/item", token)).to be(false)
    end

    it "lets Allow win when both rules are equally specific" do
      expect(robots("User-agent: *\nDisallow: /page\nAllow: /page\n").allowed?("/page", token)).to be(true)
      expect(robots("User-agent: *\nAllow: /page\nDisallow: /page\n").allowed?("/page", token)).to be(true)
    end

    it "allows paths that no rule matches" do
      expect(robots("User-agent: *\nDisallow: /private/\n").allowed?("/public/", token)).to be(true)
    end

    it "matches rules as path prefixes" do
      rules = robots("User-agent: *\nDisallow: /checkout\n")

      expect(rules.allowed?("/checkout", token)).to be(false)
      expect(rules.allowed?("/checkout/step-1", token)).to be(false)
      expect(rules.allowed?("/checkout.php", token)).to be(false)
      expect(rules.allowed?("/shop/checkout", token)).to be(true)
    end

    it "treats Disallow: / as disallowing everything except what a longer Allow permits" do
      rules = robots("User-agent: *\nDisallow: /\nAllow: /products/\n")

      expect(rules.allowed?("/", token)).to be(false)
      expect(rules.allowed?("/about", token)).to be(false)
      expect(rules.allowed?("/products/1", token)).to be(true)
    end

    it "treats an empty Disallow as allowing everything" do
      expect(robots("User-agent: *\nDisallow:\n").allowed?("/anything", token)).to be(true)
    end
  end

  describe "wildcards" do
    it "lets * match any sequence of characters" do
      rules = robots("User-agent: *\nDisallow: /*?_bc_fsnf=1*\nDisallow: /private*/secret\n")

      expect(rules.allowed?("/shop-all/?_bc_fsnf=1&brand=5", token)).to be(false)
      expect(rules.allowed?("/shop-all/?sort=newest", token)).to be(true)
      expect(rules.allowed?("/private-area/x/secret", token)).to be(false)
      expect(rules.allowed?("/private-area/x/public", token)).to be(true)
    end

    it "lets $ anchor the end of the path" do
      rules = robots("User-agent: *\nDisallow: /*.php$\n")

      expect(rules.allowed?("/cart.php", token)).to be(false)
      expect(rules.allowed?("/a/b/cart.php", token)).to be(false)
      expect(rules.allowed?("/cart.php?step=2", token)).to be(true)
      expect(rules.allowed?("/cart.phpx", token)).to be(true)
    end

    it "matches only the exact path for a rule that ends in $" do
      rules = robots("User-agent: *\nDisallow: /$\n")

      expect(rules.allowed?("/", token)).to be(false)
      expect(rules.allowed?("/shop-all/", token)).to be(true)
    end

    it "treats other regular-expression characters literally" do
      rules = robots("User-agent: *\nDisallow: /file.php\nDisallow: /a+b\n")

      expect(rules.allowed?("/file.php", token)).to be(false)
      expect(rules.allowed?("/fileXphp", token)).to be(true)
      expect(rules.allowed?("/a+b", token)).to be(false)
      expect(rules.allowed?("/aab", token)).to be(true)
    end

    it "uses the pattern length, wildcards included, for precedence" do
      rules = robots("User-agent: *\nAllow: /shop\nDisallow: /*.json$\n")

      expect(rules.allowed?("/shop/data.json", token)).to be(false)
      expect(rules.allowed?("/shop/data.html", token)).to be(true)
    end
  end

  describe "#crawl_delay" do
    it "returns the delay of the matching group" do
      rules = robots(<<~ROBOTS)
        User-agent: *
        Crawl-delay: 10
        Disallow: /private/

        User-agent: HandsomeCakeSupplierFeed
        Crawl-delay: 2.5
      ROBOTS

      expect(rules.crawl_delay(token)).to eq(2.5)
      expect(rules.crawl_delay("OtherBot")).to eq(10.0)
    end

    it "returns nil when the matching group has no delay" do
      expect(robots("User-agent: *\nDisallow: /private/\n").crawl_delay(token)).to be_nil
      expect(robots("User-agent: SomeBot\nCrawl-delay: 10\n").crawl_delay(token)).to be_nil
    end

    it "ignores values that are not plain numbers" do
      expect(robots("User-agent: *\nCrawl-delay: soon\n").crawl_delay(token)).to be_nil
      expect(robots("User-agent: *\nCrawl-delay: -5\n").crawl_delay(token)).to be_nil
    end

    it "uses the largest delay when a user agent has several groups" do
      expect(robots("User-agent: *\nCrawl-delay: 3\n\nUser-agent: *\nCrawl-delay: 8\n").crawl_delay(token)).to eq(8.0)
    end

    it "keeps applying the rules that follow the delay" do
      rules = robots("User-agent: *\nCrawl-delay: 10\nDisallow: /cart.php\n")

      expect(rules.crawl_delay(token)).to eq(10.0)
      expect(rules.allowed?("/cart.php", token)).to be(false)
    end
  end

  describe "parsing" do
    it "ignores comments, blank lines and unknown directives" do
      rules = robots(<<~ROBOTS)
        # robots.txt for example.com
        Sitemap: https://supplier.example.com/sitemap.xml

        User-agent: * # everyone
        Disallow: /private/ # keep out
        Host: supplier.example.com
        this line has no separator
      ROBOTS

      expect(rules.allowed?("/private/a", token)).to be(false)
      expect(rules.allowed?("/public/a", token)).to be(true)
    end

    it "ignores rules that appear before any user-agent line" do
      expect(robots("Disallow: /\nUser-agent: *\nDisallow: /private/\n").allowed?("/public", token)).to be(true)
    end

    it "accepts Windows line endings" do
      rules = robots("User-agent: *\r\nDisallow: /private/\r\nCrawl-delay: 4\r\n")

      expect(rules.allowed?("/private/a", token)).to be(false)
      expect(rules.crawl_delay(token)).to eq(4.0)
    end

    it "adds the leading slash to a path that lacks one" do
      expect(robots("User-agent: *\nDisallow: /private/\n").allowed?("private/a", token)).to be(false)
    end

    it "always allows /robots.txt itself" do
      expect(described_class.disallow_all.allowed?("/robots.txt", token)).to be(true)
    end

    it "exposes the parsed groups" do
      groups = robots("User-agent: A\nUser-agent: B\nDisallow: /x\nCrawl-delay: 1\n").groups

      expect(groups.size).to eq(1)
      expect(groups.first.agents).to eq(%w[a b])
      expect(groups.first.rules.map(&:pattern)).to eq([ "/x" ])
      expect(groups.first.crawl_delay).to eq(1.0)
    end
  end

  describe "an empty file" do
    it "allows everything" do
      [ "", nil, "\n\n", "# nothing to see here\n" ].each do |body|
        rules = robots(body)

        expect(rules.allowed?("/", token)).to be(true)
        expect(rules.allowed?("/shop-all/?sort=newest", token)).to be(true)
        expect(rules.crawl_delay(token)).to be_nil
        expect(rules.matched_agent(token)).to be_nil
      end
    end
  end

  describe ".allow_all" do
    it "places no restrictions on any crawler" do
      rules = described_class.allow_all

      expect(rules.allowed?("/", token)).to be(true)
      expect(rules.allowed?("/admin/secret", token)).to be(true)
      expect(rules.crawl_delay(token)).to be_nil
    end
  end

  describe ".disallow_all" do
    it "disallows every path for every crawler" do
      rules = described_class.disallow_all

      expect(rules.allowed?("/", token)).to be(false)
      expect(rules.allowed?("/shop-all/", token)).to be(false)
      expect(rules.allowed?("/shop-all/", "AnyOtherBot")).to be(false)
      expect(rules.matched_agent(token)).to eq("*")
    end
  end

  describe "the supplier's real robots.txt" do
    let(:rules) { robots(fnc_fixture("robots.txt")) }

    it "governs a generic crawler by the wildcard group" do
      expect(rules.matched_agent(token)).to eq("*")
    end

    it "disallows the catalogue for a generic crawler" do
      expect(rules.allowed?("/shop-all/", token)).to be(false)
      expect(rules.allowed?("/shop-all/?sort=newest", token)).to be(false)
    end

    it "disallows every other page for a generic crawler" do
      expect(rules.allowed?("/", token)).to be(false)
      expect(rules.allowed?("/pre-order-singularity-studio-messmer-with-led/", token)).to be(false)
      expect(rules.allowed?("/remote/v1/product-attributes/21577", token)).to be(false)
    end

    it "states no crawl delay for a generic crawler" do
      expect(rules.crawl_delay(token)).to be_nil
    end

    it "applies the listed-crawler group, with its crawl delay, to the crawlers it names" do
      expect(rules.matched_agent("ClaudeBot")).to eq("claudebot")
      expect(rules.crawl_delay("ClaudeBot")).to eq(10.0)
      expect(rules.allowed?("/shop-all/", "ClaudeBot")).to be(true)
      expect(rules.allowed?("/checkout", "ClaudeBot")).to be(false)
      expect(rules.allowed?("/shop-all/?_bc_fsnf=1&brand=12", "ClaudeBot")).to be(false)
      expect(rules.allowed?("/shop-all/?sort=newest&_bc_fsnf=1", "omgilibot")).to be(false)
    end

    it "applies the AdsBot group only to AdsBot" do
      expect(rules.matched_agent("AdsBot-Google")).to eq("adsbot-google")
      expect(rules.allowed?("/shop-all/", "AdsBot-Google")).to be(true)
      expect(rules.allowed?("/cart.php", "AdsBot-Google")).to be(false)
      expect(rules.allowed?("/admin/settings", "AdsBot-Google")).to be(false)
    end
  end
end
