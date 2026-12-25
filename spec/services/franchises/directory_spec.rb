require "rails_helper"

RSpec.describe Franchises::Directory do
  subject(:directory) { described_class.new }

  describe "#find" do
    it "finds a franchise under its name, however it is written" do
      franchise = create(:franchise, name: "Re:Zero", official_name: "Re:Zero - Starting Life in Another World")

      [ "Re:Zero", "re zero", "ReZero", "RE:ZERO – Starting Life in Another World" ].each do |spelling|
        expect(directory.find(spelling)).to eq(franchise)
      end
    end

    it "finds nothing for an unknown or empty name" do
      create(:franchise, name: "One Piece")

      expect(directory.find("One Punch Man")).to be_nil
      expect(directory.find(nil)).to be_nil
      expect(directory.find("  ")).to be_nil
    end
  end

  describe "#register" do
    it "creates a franchise with its names as aliases" do
      franchise = directory.register(name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime", origin: "model", confidence: "high", evidence: { "product_id" => 1 })

      expect(franchise).to have_attributes(name: "Tensura", official_name: "That Time I Got Reincarnated as a Slime", status: "proposed", origin: "model", confidence: "high")
      expect(franchise.full_name).to eq("That Time I Got Reincarnated as a Slime")
      expect(franchise.aliases.pluck(:name)).to contain_exactly("Tensura", "That Time I Got Reincarnated as a Slime")
      expect(directory.find("that time i got reincarnated as a slime")).to eq(franchise)
    end

    it "never creates a franchise twice for another spelling" do
      first = directory.register(name: "Jujutsu Kaisen", origin: "model")

      expect(directory.register(name: "jujutsu-kaisen", origin: "model")).to eq(first)
      expect(directory.register(name: "JJK", official_name: "Jujutsu Kaisen", origin: "model")).to eq(first)
      expect(Franchise.count).to eq(1)
      expect(directory.find("JJK")).to eq(first)
    end

    it "does not turn a confirmed franchise back into a proposal" do
      confirmed = create(:franchise, name: "One Piece", status: "confirmed")

      expect(directory.register(name: "one piece", origin: "model", status: "proposed")).to eq(confirmed)
      expect(confirmed.reload.status).to eq("confirmed")
    end

    it "has no official name when it is the same as the name" do
      expect(directory.register(name: "Bleach", official_name: "bleach", origin: "model").official_name).to be_nil
    end
  end

  it "keeps the names without the spaces around and between them, registered or renamed, and no empty official name" do
    franchise = directory.register(name: "  Made-up   Saga ", official_name: " The Long  Title of a Made-up Saga ", origin: "manual")
    expect(franchise).to have_attributes(name: "Made-up Saga", official_name: "The Long Title of a Made-up Saga")

    directory.rename(franchise, name: " Other   Saga", official_name: "  ")
    expect(franchise.reload).to have_attributes(name: "Other Saga", official_name: nil)
    directory.rename(franchise, name: "Other Saga", official_name: "other  saga")
    expect(franchise.reload.official_name).to be_nil
  end

  describe "#add_alias" do
    it "adds a spelling once" do
      franchise = create(:franchise, name: "Jujutsu Kaisen")

      expect(directory.add_alias(franchise, "JJK")).to be(true)
      expect(directory.add_alias(franchise, "jjk")).to be(true)
      expect(franchise.aliases.count).to eq(2)
    end

    it "does not move a spelling from one franchise to another" do
      naruto = create(:franchise, name: "Naruto")
      boruto = create(:franchise, name: "Boruto")

      expect(directory.add_alias(boruto, "Naruto")).to be(false)
      expect(directory.find("naruto")).to eq(naruto)
    end
  end

  # #115: the category is a person's value, and one of the shop's.
  describe "#set_category" do
    let(:franchise) { create(:franchise, name: "Sekiro", status: "proposed") }
    let(:shop) { [ "Anime and Manga", "Computer Games" ] }

    it "files the franchise under a category of the shop, with who and when, and changes nothing else of it" do
      now = Time.zone.local(2026, 12, 23, 10)

      expect(directory.set_category(franchise, " Computer  Games ", by: "anna@example.com", categories: shop, now: now)).to be(true)
      expect(franchise.reload).to have_attributes(category: "Computer Games", category_set_by: "anna@example.com", category_set_at: now, status: "proposed")
      expect(directory.set_category(franchise, "Computer Games", by: "ben@example.com", categories: shop)).to be(false)
      expect(franchise.reload.category_set_by).to eq("anna@example.com")
      expect(directory.set_category(franchise, "Anime and Manga", by: "ben@example.com", categories: shop)).to be(true)
      expect(franchise.reload).to have_attributes(category: "Anime and Manga", category_set_by: "ben@example.com")
    end

    it "refuses a category the shop does not have, a missing one, and every one while no category of the shop is known" do
      [ [ "Board Games", shop, "Category \"Board Games\" is not one of the shop's categories" ], [ " ", shop, "Category is missing: choose one of the shop's" ],
        [ nil, shop, "Category is missing: choose one of the shop's" ], [ "Computer Games", [], "Category \"Computer Games\" is not one of the shop's categories" ] ].each do |category, known, message|
        expect { directory.set_category(franchise, category, by: "anna@example.com", categories: known) }
          .to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record.errors.full_messages).to eq([ message ]) }
      end
      expect(franchise.reload).to have_attributes(category: nil, category_set_by: nil, category_set_at: nil)
    end

    it "takes the categories from the latest reading of the shop's references where none are given" do
      expect { directory.set_category(franchise, "Computer Games", by: "anna@example.com") }.to raise_error(ActiveRecord::RecordInvalid)

      ShopReference.create!(kind: "metafield_definition", shop_id: "gid://shopify/MetafieldDefinition/10", handle: "hsmc_meta.category", name: "Category", name_key: "category",
                            data: { "type" => "single_line_text_field", "choices" => shop }, read_at: Time.current)
      expect(directory.set_category(franchise, "Computer Games", by: "anna@example.com")).to be(true)
    end
  end

  # #115 and its review: the shop's entry is the franchise's, by a creation, by the reading before it, or by a person's word.
  describe "#link_entry" do
    let(:franchise) { create(:franchise, name: "Sakamoto Days", status: "confirmed") }
    let(:id) { "gid://shopify/Metaobject/77" }

    it "links the franchise, remembers the shop's spelling, and adds the entry to the stored references with its mark" do
      directory.link_entry(franchise, id: id, name: "SAKAMOTO DAYS: The Series", handle: "sakamoto-days", type: "franchise", created: true)

      expect(franchise.reload).to have_attributes(shopify_metaobject_id: id, status: "confirmed", name: "Sakamoto Days")
      expect(directory.find("Sakamoto Days - the series")).to eq(franchise)
      expect(ShopReference.find_by!(shop_id: id)).to have_attributes(kind: "entry", reference_type: "franchise", handle: "sakamoto-days", name: "SAKAMOTO DAYS: The Series", data: { "created_by_import" => true })
    end

    it "marks an entry it did not create as found, and leaves a row the references already have as it is" do
      directory.link_entry(franchise, id: id, name: "Sakamoto Days", type: "franchise")
      expect(ShopReference.find_by!(shop_id: id).data).to eq("created_by_import" => false)

      other = create(:franchise, name: "Kaiju No. 8", status: "confirmed")
      stored = ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/78", handle: "kaiju", name: "Kaiju No. 8", name_key: "kaijuno8",
                                     data: { "category" => "Anime and Manga" }, read_at: 1.day.ago)
      directory.link_entry(other, id: stored.shop_id, name: "Kaiju No. 8", type: "franchise", created: true)

      expect(other.reload.shopify_metaobject_id).to eq(stored.shop_id)
      expect(ShopReference.where(shop_id: stored.shop_id).sole).to have_attributes(data: { "category" => "Anime and Manga" }, read_at: stored.reload.read_at)
    end

    it "is one step: a link that cannot be stored leaves nothing behind" do
      allow(Shopify::References).to receive(:add_entry).and_raise(ActiveRecord::RecordInvalid)

      expect { directory.link_entry(franchise, id: id, name: "Sakamoto Day", type: "franchise") }.to raise_error(ActiveRecord::RecordInvalid)

      expect(franchise.reload.shopify_metaobject_id).to be_nil
      expect(directory.find("Sakamoto Day")).to be_nil
    end
  end

  describe "#unlink_entry" do
    it "takes the link away and nothing else: the franchise, its spellings and its category stay" do
      franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed", category: "Anime and Manga", shopify_metaobject_id: "gid://shopify/Metaobject/77")
      directory.add_alias(franchise, "SakaDays")

      directory.unlink_entry(franchise)

      expect(franchise.reload).to have_attributes(shopify_metaobject_id: nil, status: "confirmed", category: "Anime and Manga")
      expect(directory.find("SakaDays")).to eq(franchise)
    end
  end

  describe "#merge" do
    let(:person) { { category_set_by: "anna@example.com", category_set_at: Time.zone.local(2026, 12, 20, 9) } }

    # Review of #115: a person's category is not lost with the row.
    it "keeps the category a person chose where the remaining franchise has none, with who chose it and when" do
      proposal = create(:franchise, name: "Sakamoto Days", status: "confirmed", category: "Anime and Manga", **person)
      remaining = create(:franchise, name: "Sakamoto", status: "confirmed")

      directory.merge(proposal, into: remaining)

      expect(remaining.reload).to have_attributes(category: "Anime and Manga", **person)
      expect(directory.find("Sakamoto Days")).to eq(remaining)
    end

    it "leaves the remaining franchise's own category, and gives it none where neither has one" do
      proposal = create(:franchise, name: "Sakamoto Days", category: "Anime and Manga", **person)
      remaining = create(:franchise, name: "Sakamoto", category: "Computer Games", category_set_by: "ben@example.com")
      directory.merge(proposal, into: remaining)
      expect(remaining.reload).to have_attributes(category: "Computer Games", category_set_by: "ben@example.com")

      directory.merge(create(:franchise, name: "Kaiju"), into: (bare = create(:franchise, name: "Kaiju No. 8")))
      expect(bare.reload).to have_attributes(category: nil, category_set_by: nil, category_set_at: nil)
    end
  end

  # Main or side (#121): a person's word per franchise.
  describe "#sort" do
    let(:at) { Time.zone.local(2026, 12, 24, 9) }
    let!(:one) { create(:franchise, name: "One") }
    let!(:two) { create(:franchise, name: "Two") }
    let!(:three) { create(:franchise, name: "Three") }

    # What the page showed for each franchise: its standing in the database then, "" where nobody had sorted it.
    def shown(*franchises) = franchises.to_h { |franchise| [ franchise.id, franchise.reload.standing.to_s ] }

    it "writes main or side for every franchise named, with who and when, and returns those that changed" do
      sorting = directory.sort({ one.id.to_s => "main", two.id => "side" }, shown: { one.id.to_s => "", two.id => "" }, by: "anna@example.com", now: at)

      expect(sorting.changed).to contain_exactly(one, two)
      expect(sorting.kept).to eq([])
      expect(one.reload).to have_attributes(standing: "main", standing_set_by: "anna@example.com", standing_set_at: at, sorted?: true)
      expect(two.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com", standing_set_at: at)
      expect(three.reload).to have_attributes(standing: nil, standing_set_by: nil, standing_set_at: nil, sorted?: false)
    end

    it "leaves a franchise that has the standing already with who said it first, and changes nothing else of a franchise" do
      directory.sort({ one.id => "main", two.id => "side" }, shown: shown(one, two), by: "anna@example.com", now: at)
      before = one.reload.attributes

      sorting = directory.sort({ one.id => "main", two.id => "main" }, shown: shown(one, two), by: "ben@example.com", now: at + 1.day)

      expect(sorting.changed).to eq([ two ])
      expect(one.reload.attributes).to eq(before)
      expect(two.reload).to have_attributes(standing: "main", standing_set_by: "ben@example.com", standing_set_at: at + 1.day, status: "confirmed", category: nil)
    end

    # Two people sort at the same time: only a person's change is written, never a page's age.
    describe "from a page that was loaded before somebody else saved" do
      it "does not put back a row the person left as the page showed it" do
        page = shown(one, two, three)
        directory.sort({ one.id => "main", two.id => "side" }, shown: page, by: "anna@example.com", now: at)

        # Ben's page still shows all three as not sorted, with "side" preselected; he changes only Three.
        sorting = directory.sort({ one.id => "side", two.id => "side", three.id => "main" }, shown: page, by: "ben@example.com", now: at + 1.hour)

        expect(sorting.changed).to eq([ three ])
        expect(sorting.kept).to eq([ one ])
        expect(one.reload).to have_attributes(standing: "main", standing_set_by: "anna@example.com", standing_set_at: at)
        expect(two.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com")
        expect(three.reload).to have_attributes(standing: "main", standing_set_by: "ben@example.com")
      end

      it "leaves a sorted row alone that the person did not touch, whatever it is by now" do
        directory.sort({ one.id => "main" }, shown: shown(one), by: "anna@example.com", now: at)
        page = shown(one)
        directory.sort({ one.id => "side" }, shown: page, by: "ben@example.com", now: at + 1.hour)

        sorting = directory.sort({ one.id => "main" }, shown: page, by: "anna@example.com", now: at + 2.hours)

        expect([ sorting.changed, sorting.kept ]).to eq([ [], [] ])
        expect(one.reload).to have_attributes(standing: "side", standing_set_by: "ben@example.com")
      end

      it "writes a row the person changed, also where somebody else changed it meanwhile: it is their word, and the later one" do
        directory.sort({ one.id => "main" }, shown: shown(one), by: "anna@example.com", now: at)
        page = shown(one)
        directory.sort({ one.id => "side" }, shown: page, by: "ben@example.com", now: at + 1.hour)
        directory.sort({ one.id => "main" }, shown: shown(one), by: "ben@example.com", now: at + 2.hours)

        sorting = directory.sort({ one.id => "side" }, shown: page, by: "anna@example.com", now: at + 3.hours)

        expect(sorting.changed).to eq([ one ])
        expect(one.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com", standing_set_at: at + 3.hours)
      end
    end

    it "writes the preselected proposal of a row nobody sorted, as the page says" do
      sorting = directory.sort({ one.id => "side", two.id => "main" }, shown: { one.id => "", two.id => "" }, by: "anna@example.com", now: at)

      expect(sorting.changed).to contain_exactly(one, two)
      expect(one.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com", standing_set_at: at)
    end

    it "is all or nothing: a value that is neither main nor side refuses the whole save" do
      [ "", "both", nil ].each do |value|
        expect { directory.sort({ one.id => "main", two.id => value }, shown: shown(one, two), by: "anna@example.com") }
          .to raise_error(ActiveRecord::RecordInvalid, /Choose main or side for "Two"/)
      end
      expect(Franchise.where.not(standing: nil)).to be_empty
    end

    it "needs to know who sorts, and passes over a franchise that is gone" do
      expect { directory.sort({ one.id => "main" }, shown: shown(one), by: " ") }.to raise_error(ArgumentError)
      expect(one.reload.standing).to be_nil
      expect(directory.sort({ 0 => "main", one.id => "side" }, shown: { 0 => "", one.id => "" }, by: "anna@example.com").changed).to eq([ one ])
    end

    it "sets one franchise, as \"Confirm\" does, and says whether it changed" do
      expect(directory.set_standing(one, "side", by: "anna@example.com", now: at)).to be(true)
      expect(directory.set_standing(one, "side", by: "ben@example.com")).to be(false)
      expect(one.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com")
    end
  end

  # A merge must not lose a person's word (#121): merging the only main franchise away would end the distance of side products.
  describe "#merge and main or side" do
    let(:at) { Time.zone.local(2026, 12, 20, 9) }

    def sorted(name, standing, by) = create(:franchise, name: name, standing: standing, standing_set_by: by, standing_set_at: at)

    it "keeps the remaining franchise's own standing, with who said it" do
      main = sorted("Sakamoto", "main", "anna@example.com")
      directory.merge(sorted("Sakamoto Days", "side", "ben@example.com"), into: main)
      expect(main.reload).to have_attributes(standing: "main", standing_set_by: "anna@example.com", standing_set_at: at)

      side = sorted("Kaiju", "side", "anna@example.com")
      directory.merge(sorted("Kaiju No. 8", "main", "ben@example.com"), into: side)
      expect(side.reload).to have_attributes(standing: "side", standing_set_by: "anna@example.com", standing_set_at: at)
    end

    it "gives a remaining franchise nobody sorted the merged one's standing, with who said it and when" do
      unsorted = create(:franchise, name: "Kaiju No. 8")
      prepared = create(:prepared_product, franchise: unsorted)

      directory.merge(sorted("Kaiju", "main", "ben@example.com"), into: unsorted)

      expect(unsorted.reload).to have_attributes(standing: "main", standing_set_by: "ben@example.com", standing_set_at: at, sorted?: true)
      # The only main franchise was merged away, and the rule still holds.
      expect(Imports::Standing.any_main?).to be(true)
      expect(Imports::Standing.of(prepared.reload).value).to eq("main")
    end

    it "leaves a remaining franchise unsorted where the merged one was not sorted either" do
      unsorted = create(:franchise, name: "Kaiju No. 8")
      directory.merge(create(:franchise, name: "Kaiju"), into: unsorted)

      expect(unsorted.reload).to have_attributes(standing: nil, standing_set_by: nil, standing_set_at: nil)
    end
  end

  describe "characters" do
    it "finds the franchise of a character, whichever way round the name is written" do
      franchise = create(:franchise, name: "Jujutsu Kaisen")
      directory.add_character(franchise, "Gojo Satoru", origin: "model")
      directory.add_character(franchise, "Satoru Gojo", origin: "model")

      expect(franchise.characters.count).to eq(1)
      expect(directory.find_by_character("Satoru Gojo")).to eq(franchise)
      expect(directory.find_by_character("Sukuna")).to be_nil
    end

    it "says nothing when two franchises have a character of that name" do
      directory.add_character(create(:franchise, name: "Fate/stay night"), "Saber", origin: "model")
      directory.add_character(create(:franchise, name: "Sword Art Online"), "Saber", origin: "model")

      expect(directory.find_by_character("Saber")).to be_nil
    end
  end

  it "lists the names a title may carry" do
    create(:franchise, name: "One Piece")
    create(:franchise, name: "Bleach", status: "proposed")

    expect(directory.names).to eq([ "Bleach", "One Piece" ])
  end
end
