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
end
