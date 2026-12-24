require "rails_helper"

# The words of the page "Scheduled runs" (#111, step 5): the tile "What the
# run does" beside the mode it speaks of, and the words of a run's stops.
RSpec.describe Admin::RunsHelper, type: :helper do
  def mode(stage, released: [], held: nil) = Imports::Automation::Mode.new(stage: stage, unknown: nil, released: released, held: held)
  def words(...) = helper.run_does(mode(...)).join(" ")

  let(:costs) { "Preparing uses AI where that is switched on, which costs money." }
  let(:keeps) { "It also keeps the stock in the shop right by itself, for the products whose stock the import keeps." }

  it "says in every stage that runs that the preparation may cost money, and that the stock is kept where its switch is on" do
    expect(words("off")).to eq("The scheduled run is off: it does nothing.")
    expect(words("dry_run")).to end_with("It creates nothing in the shop. #{costs}")
    expect(words("dry_run", released: %i[stock])).to end_with("#{costs} #{keeps}")
    expect(words("drafts", released: %i[draft stock])).to include("creates new products in the shop as drafts", costs, keeps)
    expect(words("activate", released: %i[draft activation])).to include("activates its own drafts once they have waited")
  end

  it "never says that it writes what something holds back: what holds it first, then what it would do" do
    expect(words("dry_run", released: %i[stock], held: :shop_not_named)).to eq(
      "Every hour the run prepares products and tries out what a push to the shop would do. #{costs} At the moment it writes nothing to the shop: no shop is released for its writes. " \
      "Otherwise it would keep the stock of the products whose stock the import keeps."
    )
    stopped = words("activate", released: %i[draft stock activation], held: :stopped)
    expect(stopped).to include("At the moment it writes nothing to the shop: an administrator stopped it.", "Otherwise it would create new products as drafts, keep the stock")
    expect(stopped).not_to include("It also keeps", "and creates", "and activates its own drafts once they have waited. From then on")
  end

  it "has nothing to hold back in the stage dry_run without the stock's switch" do
    expect(words("dry_run", held: :shop_not_named)).to eq(words("dry_run"))
  end

  it "has words for each reason a run asks no model or makes no dry run" do
    expect(Admin::RunsHelper::STOP_WORDS.keys).to match_array(Imports::Automation::MODEL_STOPS.keys + Imports::Automation::SHOP_STOPS.keys)
    expect(helper.stop_words("ai_budget")).to eq("AI budget used up")
    expect(helper.stop_words("shop_refused")).to eq("the shop refused access")
  end
end
