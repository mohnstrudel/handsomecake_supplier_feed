require_relative "shopify_helpers"

# The pictures of the comparison on the page "Shop inventory" (#165), made
# up: addresses, files drawn in Ruby (ImageFixtures) and stored fingerprints.
module PictureHelpers
  # The process ends in the middle, as at a restart: no error the application
  # rescues. (SystemExit itself would end the specs.)
  Killed = Class.new(Exception) # rubocop:disable Lint/InheritException
  SHOP_ENV = { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }.freeze
  CARD_HOST = "https://cdn11.bigcommerce.com".freeze

  def shop_picture_url(name) = "https://cdn.shopify.com/s/files/1/0000/made-up/#{name}.jpg?v=1&width=512"
  def card_picture_url(name) = "#{CARD_HOST}/s-made-up/images/#{name}.jpg?c=2"
  def picture_file(seed) = ImageFixtures.blocks(140, 180, seed: seed)

  # The fingerprint of picture_file(seed), without a file: another seed is another picture.
  def print_of(seed)
    random = Random.new(seed)
    Images::Fingerprint.new(version: "1", bits: (0...64).to_a.sample(32, random: random).sum { |bit| 1 << bit }, tone: Array.new(48) { random.rand(256) })
  end

  def stub_picture(url, seed: 1, **answer)
    stub_request(:get, url).to_return(status: 200, body: picture_file(seed), headers: { "Content-Type" => "image/png" }, **answer)
  end

  # A web page in place of the picture, as a host's notice or check is.
  def stub_page(url) = stub_request(:get, url).to_return(status: 200, body: "<html>Just a moment</html>", headers: { "Content-Type" => "text/html; charset=UTF-8" })

  # A picture of a product of the shop, read (seed), failed (failure) or not read yet (neither).
  def shop_picture(product, position, seed: nil, failure: nil, url: shop_picture_url("#{product}-#{position}"))
    ShopPicture.create!(shopify_product_id: "gid://shopify/Product/#{product}", media_id: "gid://shopify/MediaImage/#{product}#{position}", position: position, url: url,
                        fingerprint: seed && print_of(seed).to_s, failure: failure, read_at: (Time.current if seed || failure))
  end

  def card_picture(card, seed: nil, failure: nil, url: card.thumbnail_url, **more)
    CardPicture.create!(supplier: card.supplier, external_id: card.external_id, url: url, fingerprint: seed && print_of(seed).to_s, failure: failure, read_at: Time.current, **more)
  end

  # What a model said of a product of the shop (OlderProducts::Classes::Product) and a card, as it stands now with the stored pictures. said: the row's result, or more of it.
  def model_said(product, card, same = "yes", likelihood: { "yes" => 95, "no" => 3, "unsure" => 50 }[same], differences: [], **said)
    question = OlderProducts::ModelQuestions.question(product, card, OlderProducts::ModelQuestions.first_pictures([ product.id ])[product.id])
    run = ModelComparisonRun.first || ModelComparisonRun.create!(requested_by: "anna@example.com", questions_count: 1, state: "complete", finished_at: Time.current)
    answer = said[:result] ? {} : { result: "answered", same_statue: same, likelihood: likelihood, differences: differences, shown_pictures: question.product_pictures }
    ModelComparison.create!(model_comparison_run: run, supplier: card.supplier, **question.to_h, asked_digest: question.digest, model: "a", prompt_version: "1", rules_version: "1", **answer, **said)
  end

  # What the shop's API answers to Shopify::Pictures: { product number => media }.
  def media(id, url: shop_picture_url(id), type: "IMAGE", status: "READY")
    { "id" => "gid://shopify/MediaImage/#{id}", "mediaContentType" => type, "status" => status, "image" => (url && { "url" => url }) }
  end

  def product_media(number, nodes, more: false, cursor: nil)
    { "id" => "gid://shopify/Product/#{number}", "media" => { "nodes" => nodes, "pageInfo" => { "hasNextPage" => more, "endCursor" => cursor } } }
  end

  # Answers ShopPictures for whichever products are asked for; one not named is gone from the shop.
  def shop_pictures_answer(products)
    lambda { |variables| shopify_ok({ "nodes" => variables["ids"].map { |id| products[id[/\d+\z/].to_i]&.then { |nodes| product_media(id[/\d+\z/], nodes) } } }) }
  end
end

RSpec.configure { |config| config.include PictureHelpers }
