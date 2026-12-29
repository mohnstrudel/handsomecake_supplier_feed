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

  # Shopify's rule at the most: an object 1, a list as often as its "first".
  it "asks for no more at once than one query may cost, counted at the most" do
    media = 2
    expect(described_class::PRODUCTS * (2 + described_class::MEDIA * media)).to be <= 900
    expect(2 + described_class::MEDIA_PAGE * media).to be <= 900
    expect(described_class::QUERY).to include("media(first: #{described_class::MEDIA})")
  end

  it "asks for half as many products where the shop says the query costs too much, goes on with that number, and reads each product once" do
    stub_const("#{described_class}::PRODUCTS", 4)
    answer = shop_pictures_answer((1..7).to_h { |id| [ id, [ media(id * 10) ] ] })
    too_large = shopify_failure({ "message" => "Query cost is 1200, which exceeds the single query max cost limit (1000).", "extensions" => { "code" => "MAX_COST_EXCEEDED", "cost" => 1200, "maxCost" => 1000 } })
    stub_shop("ShopPictures" => ->(variables) { variables["ids"].size > 2 ? too_large : answer.call(variables) })

    expect(read(*1..7).keys).to eq((1..7).map { |id| gid(id) })
    expect(shopify_requests.map { |body| body["variables"]["ids"].size }).to eq([ 4, 2, 2, 2, 1 ])

    stub_shop("ShopPictures" => too_large)
    expect { read(1, 2) }.to incomplete("Query cost is 1200")
  end

  it "leaves out a product whose only picture the shop is still processing: it is not one without a picture" do
    stub_shop("ShopPictures" => shop_pictures_answer(1 => [ media(11, url: nil, status: "PROCESSING") ], 2 => [ media(21, url: nil, status: "FAILED") ], 3 => [ media(31, url: nil, type: "VIDEO") ]))
    expect(read(1, 2, 3)).to eq(gid(2) => [], gid(3) => [])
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
    expect { read(1, 2) }.to incomplete("")
    # Only a query that costs too much is asked again, for fewer.
    expect(shopify_requests.size).to eq(1)

    first = shopify_ok({ "nodes" => [ product_media(1, [ media(11) ], more: true, cursor: "a") ] })
    stub_shop("ShopPictures" => first, "ShopPicturesOfProduct" => shopify_ok({ "product" => nil }))
    expect { read(1) }.to incomplete("was gone")

    stub_shop("ShopPictures" => first, "ShopPicturesOfProduct" => shopify_ok({ "product" => product_media(1, [ media(12) ], more: true, cursor: "a") }))
    expect { read(1) }.to incomplete("did not end")
  end
end
