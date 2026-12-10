require "rails_helper"

RSpec.describe "Admin dashboard", type: :request do
  let(:fnc) { create(:fnc_supplier) }

  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)
  def card(product) = page.at_css("a[href='/admin/products/#{product.id}']")

  describe "Latest products" do
    it "shows each product's image at the overview size with its larger preview, and the placeholder where there is none" do
      pictured = create(:product, :published, supplier: fnc, original_title: "Pictured Statue", published_at: 1.hour.ago,
                                              thumbnail_url: "https://cdn11.bigcommerce.com/s-x/images/stencil/320w/products/21577/1/front.jpg?c=2")
      bare = create(:product, :published, supplier: fnc, original_title: "Bare Statue", published_at: 2.hours.ago)

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(card(pictured).text.squish).to include("Pictured Statue")
      expect_thumbnail(card(pictured), pictured.thumbnail_url)
      expect_placeholder(card(bare))
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe "Shop" do
    def tile(id) = page.at_css("##{id}")
    def tile_text(id) = tile(id).text.squish
    def link(id, text) = tile(id).css("a").find { |link| link.text.squish == text }

    # The number of prepared products the list behind a link shows.
    def listed(href)
      get href
      expect(response).to have_http_status(:ok)
      page.text.squish[/(\d+) results?\b/, 1].to_i
    end

    it "shows how many products are in the shop and how they stand, from the database, each number linked to the list it counts" do
      shop_in_every_state

      get "/admin"

      expect(response).to have_http_status(:ok)
      expect(tile_text("in-the-shop")).to eq("In the shop 7 3 with something open 2 created by the import · 5 the shop had already")
      expect(tile_text("status-when-read")).to start_with("Status when last read 2 active · 2 draft · 1 archived 2 not read yet · oldest reading")
      expect(tile("status-when-read").at_css("time[datetime]")).to be_present
      expect(tile_text("ready-not-in-the-shop")).to eq("Ready, not in the shop yet 2 ready and without a link")
      expect(tile_text("prepared")).to eq("Prepared 13 5 ready · 2 excluded")
      expect(tile_text("supplier-listings")).to eq("Supplier listings 13 not delisted, excluded ones included")
      expect(tile("supplier-listings").at_css("a")).to be_nil
      expect(tile("status-when-read").at_css("a")).to be_nil
      expect(a_request(:any, //)).not_to have_been_made

      links = {
        [ "in-the-shop", "7" ] => [ "/admin/imports?shop=yes", 7 ],
        [ "in-the-shop", "3 with something open" ] => [ "/admin/imports?shop=open", 3 ],
        [ "in-the-shop", "2 created by the import" ] => [ "/admin/imports?shop=created", 2 ],
        [ "in-the-shop", "5 the shop had already" ] => [ "/admin/imports?shop=existing", 5 ],
        [ "ready-not-in-the-shop", "2" ] => [ "/admin/imports?shop=no&state=ready", 2 ],
        [ "prepared", "13" ] => [ "/admin/imports", 13 ],
        [ "prepared", "5 ready" ] => [ "/admin/imports?state=ready", 5 ],
        [ "prepared", "2 excluded" ] => [ "/admin/imports?state=excluded", 2 ]
      }
      hrefs = links.keys.to_h { |id, text| [ [ id, text ], link(id, text)&.[]("href") ] }
      expect(hrefs.values).to eq(links.values.map(&:first))
      links.each_value { |href, count| expect(listed(href)).to eq(count), "#{href} listed another number" }
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "shows nothing to count before anything is in the shop" do
      get "/admin"

      expect(tile_text("in-the-shop")).to eq("In the shop 0 0 with something open 0 created by the import · 0 the shop had already")
      expect(tile_text("status-when-read")).to eq("Status when last read —")
    end
  end
end
