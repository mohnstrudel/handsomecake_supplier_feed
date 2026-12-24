# Stand-in catalogue pages for the catalogue walk (#114, part 2), in the
# storefront's own card markup, and a clock the stubbed supplier moves: a
# spec never sleeps, so the time a slice takes is what its pages say.
module CatalogueWalkHelpers
  WALK_PICTURE_TIME = Time.utc(2026, 11, 1, 12).to_i

  # A card: an ID, or a hash with :id and what differs from the plain card
  # (:title, :categories, :button, :picture_at, :no_id for a card whose ID
  # is no number, :href for another link than the listing's address, and
  # :bare for a card without the ID's attribute).
  def walk_card_html(card)
    card = { id: card } unless card.is_a?(Hash)
    id = card.fetch(:id).to_s
    url = card.fetch(:href, "#{FncHelpers::FNC_BASE}/product-#{id}/")
    title = card.fetch(:title, "【PRE-ORDER】Stand-in Studio Figure #{id}")
    categories = card.fetch(:categories, "Shop All, Shop All/Pre-Order, PRODUCTS")
    button = card.fetch(:button, "Choose Options")
    picture_at = card.fetch(:picture_at, WALK_PICTURE_TIME + id.to_i).to_i
    <<~HTML
      <li class="product"><article class="card" #{%(data-entity-id="#{card[:no_id] ? 'none' : id}") unless card[:bare]} data-name="#{title}" data-product-category="#{categories}">
        <figure class="card-figure"><a class="card-figure__link" href="#{url}"><div class="card-img-container">
          <img class="card-image" src="https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/698x707/products/#{id}/1/a.#{picture_at}.jpg?c=2" alt="#{title}">
        </div></a></figure>
        <div class="card-body"><h3 class="card-title"><a href="#{url}">#{title}</a></h3>
          <div class="card-text"><span data-product-price-without-tax class="price price--withoutTax">$89.00</span></div>
        </div>
        <div class="card-btn">#{%(<a href="#{url}" class="button button--small card-figcaption-button">#{button}</a>) if button}</div>
      </article></li>
    HTML
  end

  # count: "Showing 1 to 2 of 10", where the page states its place.
  def walk_page_html(cards, next_page: nil, count: nil)
    <<~HTML
      <!DOCTYPE html><html><head><title>Shop All</title>#{%(<link rel="next" href="#{next_page}">) if next_page}</head>
      <body><main>#{%(<div class="pagination-count">#{count}</div>) if count}
      <div id="product-listing-container"><ul class="productGrid">#{cards.map { |card| walk_card_html(card) }.join}</ul></div></main></body></html>
    HTML
  end

  # stub_walk_catalogue([ [ 110, 109 ], [ 108, 107 ] ]): page 1 links page 2,
  # the last page has no next link. Every answer moves the clock on.
  # counted: every page states its place ("Showing 3 to 4 of 4").
  def stub_walk_catalogue(pages, seconds: 240, counted: false)
    total = pages.sum(&:size)
    pages.each_with_index do |cards, index|
      number = index + 1
      first = pages.first(index).sum(&:size) + 1
      count = "Showing #{first} to #{first + cards.size - 1} of #{total}" if counted
      html = walk_page_html(cards, next_page: (fnc_catalog_url(number + 1) if number < pages.size), count: count)
      stub_walk_page(number, html, seconds: seconds)
    end
  end

  def stub_walk_page(number, html, seconds: 240)
    stub_request(:get, fnc_catalog_url(number)).to_return do
      walk_clock_advance(seconds)
      { status: 200, body: html, headers: { "Content-Type" => "text/html; charset=UTF-8" } }
    end
  end

  # A page that answers differently from request to request: the answers in
  # their order, the last one from then on.
  def stub_walk_page_in_turn(number, htmls, seconds: 240)
    answers = htmls.dup
    stub_request(:get, fnc_catalog_url(number)).to_return do
      walk_clock_advance(seconds)
      { status: 200, body: answers.size > 1 ? answers.shift : answers.first, headers: { "Content-Type" => "text/html; charset=UTF-8" } }
    end
  end

  def walk_clock_advance(seconds) = @walk_elapsed = @walk_elapsed.to_i + seconds

  # The moment the walk reads its clock at: where the spec stands, plus what
  # the supplier's answers took.
  def walk_clock = -> { Time.current + @walk_elapsed.to_i.seconds }

  def walk_requests(number) = a_request(:get, fnc_catalog_url(number))
end

RSpec.configure { |config| config.include CatalogueWalkHelpers }
