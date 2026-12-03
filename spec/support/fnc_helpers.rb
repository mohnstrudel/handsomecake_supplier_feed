# Helpers around the real (sanitised) Fanatic Anime Store pages in spec/fixtures/fnc.
module FncHelpers
  FNC_BASE = "https://www.fanaticanimestore.com".freeze
  FNC_CATALOG_URL = "#{FNC_BASE}/shop-all/?sort=newest".freeze
  FNC_PRODUCTS = {
    "messmer" => { id: "21577", url: "#{FNC_BASE}/pre-order-singularity-studio-messmer-with-led/" },
    "yagami" => { id: "21615", url: "#{FNC_BASE}/pre-order-cloudlslet-studio-1-6-1-4-yagami-light/" },
    "ruri" => { id: "21632", url: "#{FNC_BASE}/pre-order-weartdoing-studio-costume-party-ruri-hiyoko/" },
    "naruto_in_stock" => { id: "21624", url: "#{FNC_BASE}/in-stock-rocket-toys-1-6-naruto-uzumaki-sage-mode-action-figure-with-led-licensed-ex-ver/" }
  }.freeze

  def fnc_fixture(name)
    Rails.root.join("spec/fixtures/fnc", name).read(encoding: "UTF-8")
  end

  def fnc_url(name) = FNC_PRODUCTS.fetch(name)[:url]
  def fnc_id(name) = FNC_PRODUCTS.fetch(name)[:id]

  # Recorded storefront price lookups and image checks for a product fixture.
  def fnc_auxiliary(name)
    JSON.parse(fnc_fixture("#{name}.aux.json"))
  end

  def fnc_source(name, auxiliary: fnc_auxiliary(name))
    Suppliers::ProductSource.new(url: fnc_url(name), body: fnc_fixture("#{name}.html"), status: 200, auxiliary: auxiliary, fetched_at: Time.current)
  end

  def fnc_page(name)
    Suppliers::Fnc::PageDocument.new(fnc_fixture("#{name}.html"), url: fnc_url(name))
  end

  def parse_fnc_product(name, auxiliary: fnc_auxiliary(name), **options)
    Suppliers::Fnc::ProductParser.new(fnc_source(name, auxiliary: auxiliary), **options).call
  end

  # A real fixture with a targeted change, for cases the live pages did not show
  # (missing prices, broken galleries, ...). Yields the Nokogiri document.
  def mutated_fnc_html(name)
    doc = Nokogiri::HTML5(fnc_fixture("#{name}.html"), max_errors: 0)
    yield doc
    doc.to_html
  end

  def parse_fnc_html(html, name, auxiliary: {})
    source = Suppliers::ProductSource.new(url: fnc_url(name), body: html, status: 200, auxiliary: auxiliary, fetched_at: Time.current)
    Suppliers::Fnc::ProductParser.new(source).call
  end

  # Removes a "Label: value" pair from the page's specification list.
  def remove_fnc_spec_field(doc, label)
    doc.css("dl.productView-info dt").each do |term|
      next unless term.text.strip.delete_suffix(":").casecmp?(label)

      term.next_element&.remove
      term.remove
    end
  end

  # Blanks a literal string in every text node (visible text, JSON-LD, inline scripts).
  def erase_fnc_text(doc, literal)
    doc.xpath("//text()[contains(., '#{literal}')]").each { |node| node.content = node.content.gsub(literal, "") }
  end

  # --- WebMock stubs -------------------------------------------------------

  def stub_fnc_robots(body: fnc_fixture("robots.txt"), status: 200)
    stub_request(:get, "#{FNC_BASE}/robots.txt").to_return(status: status, body: body, headers: { "Content-Type" => "text/plain" })
  end

  def stub_fnc_catalog(pages = { 1 => "catalog_page_1.html" })
    pages.each do |number, fixture|
      url = number == 1 ? FNC_CATALOG_URL : "#{FNC_BASE}/shop-all/?sort=newest&page=#{number}"
      stub_request(:get, url).to_return(status: 200, body: fnc_fixture(fixture), headers: { "Content-Type" => "text/html; charset=UTF-8" })
    end
  end

  # Stubs everything the adapter requests for one product: the page, the
  # storefront price lookups and the HEAD checks of the original images.
  def stub_fnc_product(name, body: nil)
    auxiliary = fnc_auxiliary(name)
    stub_request(:get, fnc_url(name)).to_return(status: 200, body: body || fnc_fixture("#{name}.html"), headers: { "Content-Type" => "text/html; charset=UTF-8" })

    lookups = Array(auxiliary["option_prices"])
    stub_request(:post, "#{FNC_BASE}/remote/v1/product-attributes/#{fnc_id(name)}").to_return do |request|
      form = URI.decode_www_form(request.body.to_s)
      selection = form.filter_map { |key, value| [ key[/\Aattribute\[(\d+)\]\z/, 1], value ] if key.start_with?("attribute[") }.to_h
      lookup = lookups.find { |entry| entry["selection"] == selection }
      lookup ? { status: lookup["status"], body: lookup["body"], headers: { "Content-Type" => "application/json" } } : { status: 404, body: "" }
    end

    Hash(auxiliary["image_checks"]).each do |url, check|
      stub_request(:head, url).to_return(status: check["status"], headers: { "Content-Type" => check["content_type"], "Content-Length" => check["byte_size"].to_s, "ETag" => %("#{check['etag']}") })
    end
  end

  def fnc_catalog_url(page = 1)
    page == 1 ? FNC_CATALOG_URL : "#{FNC_CATALOG_URL}&page=#{page}"
  end

  # A catalog page in the storefront's own card markup, for scenarios that need
  # exact control over which products are listed. An entry is an ID (a
  # synthetic product) or the name of a real product fixture.
  def fnc_catalog_html(entries, next_page: nil)
    cards = entries.map do |entry|
      id, url, title =
        if FNC_PRODUCTS.key?(entry.to_s) then [ fnc_id(entry.to_s), fnc_url(entry.to_s), "Fixture #{entry}" ]
        else [ entry.to_s, "#{FNC_BASE}/product-#{entry}/", "Product #{entry}" ]
        end
      <<~HTML
        <li class="product"><article class="card" data-entity-id="#{id}" data-name="#{title}">
          <figure class="card-figure"><a class="card-figure__link" href="#{url}"><div class="card-img-container">
            <img class="card-image" src="https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/698x707/products/#{id}/1/a.jpg?c=2" alt="#{title}">
          </div></a></figure>
          <div class="card-body"><h3 class="card-title"><a href="#{url}">#{title}</a></h3>
            <div class="card-text"><span data-product-price-without-tax class="price price--withoutTax">$89.00</span></div>
          </div>
        </article></li>
      HTML
    end
    <<~HTML
      <!DOCTYPE html><html><head><title>Shop All</title>#{%(<link rel="next" href="#{next_page}">) if next_page}</head>
      <body><main><div id="product-listing-container"><ul class="productGrid">#{cards.join}</ul></div></main></body></html>
    HTML
  end

  # stub_fnc_catalog_pages([ [ 105, 104 ], [ 103, 102 ] ]) stubs page 1 and 2.
  # more: true makes the last page link to a further (unstubbed) page.
  def stub_fnc_catalog_pages(pages, more: false)
    pages.each_with_index do |entries, index|
      number = index + 1
      next_page = number < pages.size || more ? fnc_catalog_url(number + 1) : nil
      stub_request(:get, fnc_catalog_url(number))
        .to_return(status: 200, body: fnc_catalog_html(entries, next_page: next_page), headers: { "Content-Type" => "text/html; charset=UTF-8" })
    end
  end

  # Every product page that is not stubbed explicitly answers 404.
  def stub_fnc_unknown_products
    stub_request(:get, %r{\A#{Regexp.escape(FNC_BASE)}/[a-z0-9\-_%]+/\z}i).to_return(status: 404, body: "Not found")
  end
end
