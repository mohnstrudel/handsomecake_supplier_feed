require "rails_helper"

# The addresses of the pictures of the shop's compared products (#165): by
# queries, to the last page, complete or an error.
RSpec.describe Shopify::Pictures do
  include ShopifyHelpers

  def gid(number) = "gid://shopify/Product/#{number}"
  def read(*numbers) = described_class.new(client: shopify_client).call(numbers.map { |number| gid(number) })
  def incomplete(why) = raise_error(Shopify::NotReadError, /not read completely: .*#{why}/)

  it "gives each product's pictures in the shop's order, numbered among the pictures alone" do
    stub_shop("ShopPictures" => shop_pictures_answer(1 => [ media(11), media(12, url: nil, type: "VIDEO"), media(13), media(14, url: nil, status: "PROCESSING"), media(15) ], 2 => []))

    found = read(1, 2)

    expect(found.keys).to eq([ gid(1), gid(2) ])
    expect(found[gid(1)].map { |picture| [ picture.media_id[/\d+/], picture.position, picture.url ] }).to eq([ [ "11", 1, shop_picture_url(11) ], [ "13", 2, shop_picture_url(13) ], [ "15", 3, shop_picture_url(15) ] ])
    expect(found[gid(2)]).to eq([])
  end

  it "asks by queries that change nothing, for so many products at a time, and leaves out one the shop no longer has" do
    stub_const("#{described_class}::PRODUCTS", 2)
    stub_shop("ShopPictures" => shop_pictures_answer(1 => [ media(11) ], 3 => [ media(31) ]))

    expect(read(1, 2, 3).keys).to eq([ gid(1), gid(3) ])
    expect(shopify_requests.map { |body| body["variables"]["ids"].size }).to eq([ 2, 1 ])
    expect([ described_class::QUERY, described_class::MORE ].map { |query| Shopify::Document.read_only?(query) }).to eq([ true, true ])
  end

  it "reads a product with more pictures than one page to the last" do
    pages = { "a" => product_media(1, [ media(12) ], more: true, cursor: "b"), "b" => product_media(1, [ media(13) ]) }
    stub_shop("ShopPictures" => shopify_ok({ "nodes" => [ product_media(1, [ media(11) ], more: true, cursor: "a") ] }),
              "ShopPicturesOfProduct" => ->(variables) { shopify_ok({ "product" => pages.fetch(variables["after"]) }) })

    expect(read(1)[gid(1)].map { |picture| [ picture.media_id[/\d+/], picture.position ] }).to eq([ [ "11", 1 ], [ "12", 2 ], [ "13", 3 ] ])
  end

  it "is an error where an answer lacks something, never a shorter list" do
    answers = {
      "every product" => { "nodes" => [] }, "another product" => { "nodes" => [ product_media(2, []) ] }, "no list of pictures" => { "nodes" => [ { "id" => gid(1) } ] },
      "whether a product has more" => { "nodes" => [ product_media(1, []).merge("media" => { "nodes" => [], "pageInfo" => {} }) ] },
      "where a product's next pictures start" => { "nodes" => [ product_media(1, [ media(11) ], more: true) ] },
      "no address" => { "nodes" => [ product_media(1, [ media(11, url: nil) ]) ] }, "no ID" => { "nodes" => [ product_media(1, [ { "mediaContentType" => "IMAGE" } ]) ] }
    }
    answers.each do |why, answer|
      stub_shop("ShopPictures" => shopify_ok(answer))
      expect { read(1) }.to incomplete(why), why
    end
  end

  it "is an error where the shop answers with one, where a product goes while it is read, and where its pictures do not end" do
    stub_shop("ShopPictures" => shopify_failure({ "message" => "Internal error" }))
    expect { read(1) }.to incomplete("")

    first = shopify_ok({ "nodes" => [ product_media(1, [ media(11) ], more: true, cursor: "a") ] })
    stub_shop("ShopPictures" => first, "ShopPicturesOfProduct" => shopify_ok({ "product" => nil }))
    expect { read(1) }.to incomplete("was gone")

    stub_shop("ShopPictures" => first, "ShopPicturesOfProduct" => shopify_ok({ "product" => product_media(1, [ media(12) ], more: true, cursor: "a") }))
    expect { read(1) }.to incomplete("did not end")
  end
end
