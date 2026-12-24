require "rails_helper"

# The page "Option words" (#99): which words of the supplier's options the
# shop has no entry for, read from the database, with nothing to press.
RSpec.describe "Admin option words", type: :request do
  let(:supplier) { create(:fnc_supplier) }

  before { sign_in_admin(create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD)) }

  def listing(*values, title: "Made-up Studio Hero")
    product = supplier_listing(supplier: supplier, original_title: title, images: 0,
                               variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value } } })
    Imports::Intake.call(product)
    product
  end

  def html = Nokogiri::HTML5(response.body)
  def rows = html.css("[data-word]").map { |row| [ row["data-word"], row.at_css("[data-cell='listings']").text ] }

  it "lists the words two listings use, most used first, with links to examples, and the rest behind a tab" do
    store_shop_values(editions: %w[A B Regular])
    first = listing("Anime ver.", "Realistic ver.", title: "First <b>Hero</b>")
    listing("Anime version", "Realistic")
    listing("Anime", "Bareleg")

    get "/admin/option_words"
    expect(rows).to eq([ %w[anime 3], %w[realistic 2] ])
    expect(html.css("[data-word='anime'] [data-cell='examples'] a").map { |link| [ link["href"], link.text ] }).to include([ "/admin/products/#{first.id}/preparation#variants", "First <b>Hero</b>" ])
    expect(html.css(".tabs .tab").map { |tab| [ tab.text.squish, tab["href"], tab["aria-current"] ] }).to eq([
      [ "In 2 or more listings 2", "/admin/option_words", "true" ], [ "In one listing 1", "/admin/option_words?used=once", nil ]
    ])

    get "/admin/option_words?used=once"
    expect(rows).to eq([ %w[bareleg 1] ])
  end

  it "says that the app adds nothing and where an edition is added, offers no form, and writes, asks and queues nothing" do
    store_shop_values(editions: %w[A B Regular])
    2.times { listing("Anime") }

    # Also that it proposes no entry: the only controls of the page are links.
    writes = []
    watch = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(insert|update|delete)/i) }
    ActiveSupport::Notifications.subscribed(watch, "sql.active_record") do
      expect { get "/admin/option_words" }.not_to have_enqueued_job
    end
    expect(writes).to be_empty
    expect(html.at_css("main").text.squish).to include("The app adds nothing to the shop: create an edition yourself in Shopify (Content, Metaobjects), then open a product's page and press “Read the shop's entries again”.")
    expect(html.at_css("main").text.squish).to include("With only one, the AI may choose another edition for the other word, or the listing waits for you.", "by the scheduled run, a few with each run, if it is switched on, or when you press “Prepare again” on its page")
    expect(html.css("main form, .card button, .card input, .card select")).to be_empty
    expect(a_request(:any, /.*/)).not_to have_been_made
  end

  it "says so where the shop's entries were never read, and where there is no word" do
    listing("Anime")
    get "/admin/option_words"
    expect(html.at_css("#words").text).to include("The shop's entries have not been read")
    expect(rows).to be_empty

    store_shop_values(editions: %w[Regular Anime])
    get "/admin/option_words"
    expect(html.at_css("#words").text).to include("No word is used by two listings or more.")
  end

  it "is linked from Shop import" do
    get "/admin/imports"
    expect(html.at_css("main a[href='/admin/option_words']").text).to eq("Option words")
  end
end
