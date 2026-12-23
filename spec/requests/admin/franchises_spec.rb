require "rails_helper"

# The page "Franchises" (docs/IMPORT.md, "Franchises"; #115): the directory
# with, from the latest reading of the shop's references, the category of
# each franchise. A person's category is kept with the franchise.
RSpec.describe "Admin franchises", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let!(:admin) { sign_in_admin }
  let(:logged) { [] }

  before do
    allow(EventLog).to receive(:write).and_wrap_original do |original, level, event, context|
      logged << [ level, event, context ]
      original.call(level, event, context)
    end
  end

  def page = Nokogiri::HTML(response.body)
  def row(franchise) = page.at_css("#franchise-#{franchise.id}")
  def category_cell(franchise) = row(franchise).at_css("[data-category]")
  def options(node) = node.css("option").map(&:text)
  def shop_requests = WebMock::RequestRegistry.instance.requested_signatures.hash.keys

  # The stand-in shop read into the database: Elden Ring is mostly
  # "Computer Games", the products of Deathnote do not agree.
  def read_shop
    read_shop_references
    WebMock.reset_executed_requests!
    shopify_requests.clear
  end

  describe "the category" do
    before { read_shop }

    let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }
    let(:agreed) { Franchise.find_by!(name: "Elden Ring") }
    let(:split) { Franchise.find_by!(name: "Deathnote") }

    it "shows the shop's own category without a choice, offers the shop's categories where its products do not say, and asks for one with \"Confirm\"" do
      get admin_franchises_path

      expect(category_cell(agreed).text.squish).to eq("Computer Games as the shop's products of it")
      expect(category_cell(agreed).at_css("select")).to be_nil

      form = category_cell(split).at_css("form")
      expect(form["action"]).to eq(admin_franchise_path(split))
      expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
      expect(options(form.at_css("select[name='franchise[category]'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])

      confirm = row(proposed).at_css("form[action='#{confirm_admin_franchise_path(proposed)}']")
      expect(options(confirm.at_css("select[name='category'][required]"))).to eq([ "Category …", "Anime and Manga", "Computer Games" ])
      expect(confirm.at_css("input[type='submit']")["value"]).to eq("Confirm")
      expect(category_cell(proposed).text.squish).to eq("chosen with “Confirm”")
      # Proposed franchises come first: they hold their products back.
      expect(page.css("tbody tr").first["id"]).to eq("franchise-#{proposed.id}")
      expect(shop_requests).to be_empty
    end

    it "files a franchise under a category of the shop, with who and when, and refuses any other" do
      patch admin_franchise_path(split), params: { franchise: { category: "Computer Games" } }

      expect(split.reload).to have_attributes(category: "Computer Games", category_set_by: admin.email, name: "Deathnote")
      expect(flash[:notice]).to start_with("\"Deathnote\" is filed under \"Computer Games\". A product gets it where the shop's own products of the franchise do not say another")

      get admin_franchises_path
      expect(category_cell(split).at_css("option[selected]").text).to eq("Computer Games")
      expect(category_cell(split).text.squish).to include("chosen by #{admin.email}")

      patch admin_franchise_path(split), params: { franchise: { category: "Board Games" } }
      expect(flash[:alert]).to eq("Category \"Board Games\" is not one of the shop's categories")
      patch admin_franchise_path(split), params: { franchise: { category: "" } }
      expect(flash[:alert]).to eq("Category is missing: choose one of the shop's")
      expect(split.reload.category).to eq("Computer Games")

      patch admin_franchise_path(split), params: { franchise: { category: "Computer Games" } }
      expect(flash[:notice]).to start_with("\"Deathnote\" was filed under \"Computer Games\" already.")
      expect(logged.count { |_level, event, _context| event == "franchise.changed" }).to eq(2)
      expect(shop_requests).to be_empty
    end

    it "renames as before, and a rename does not touch the category" do
      split.update!(category: "Computer Games")

      patch admin_franchise_path(split), params: { franchise: { name: "Death Note", official_name: "", category: "Anime and Manga" } }

      expect(split.reload).to have_attributes(name: "Death Note", category: "Computer Games")
      expect(flash[:notice]).to start_with("Renamed to \"Death Note\".")
    end
  end

  describe "\"Confirm\"" do
    let!(:proposed) { create(:franchise, name: "Sakamoto Days", status: "proposed", origin: "model") }
    let!(:prepared) { create(:prepared_product, franchise: proposed) }

    it "confirms the franchise in the app with its category, and says that the shop has no entry for it: nothing claims it is a franchise of the shop" do
      read_shop

      patch confirm_admin_franchise_path(proposed), params: { category: "Anime and Manga" }

      expect(proposed.reload).to have_attributes(status: "confirmed", category: "Anime and Manga", category_set_by: admin.email, shopify_metaobject_id: nil)
      expect(flash[:notice]).to start_with(
        "\"Sakamoto Days\" is confirmed in the app and filed under \"Anime and Manga\". The shop has no entry for it yet, and its products are not pushed until it has: " \
        "create the entry in Shopify (Content, Metaobjects), then read the shop's entries again on a product's page."
      )
      expect(flash[:notice]).to include("1 prepared product(s) updated")
      expect(flash[:notice]).not_to include("is a franchise of the shop")
      expect(shop_requests).to be_empty
      expect(enqueued_jobs).to be_empty
    end

    it "asks for the category where the shop's categories are known, and confirms nothing without one or with one the shop does not have" do
      read_shop

      patch confirm_admin_franchise_path(proposed)
      expect(flash[:alert]).to eq("Not confirmed. Choose the category the shop files \"Sakamoto Days\" under: its products get their category and product type from it.")
      patch confirm_admin_franchise_path(proposed), params: { category: "Board Games" }
      expect(flash[:alert]).to eq("Category \"Board Games\" is not one of the shop's categories")

      expect(proposed.reload).to have_attributes(status: "proposed", category: nil)
    end

    it "works as before where the shop was never read: no category is asked for, and the message says what is not known" do
      get admin_franchises_path
      expect(row(proposed).at_css("select[name='category']")).to be_nil
      expect(page.text.squish).to include("The shop's entries were not read yet: its categories and which franchises it has are not known here.")

      patch confirm_admin_franchise_path(proposed)

      expect(proposed.reload).to have_attributes(status: "confirmed", category: nil)
      expect(flash[:notice]).to start_with("\"Sakamoto Days\" is confirmed in the app. Whether the shop has an entry for it is not known here: the shop's entries were not read yet.")
    end
  end
end
