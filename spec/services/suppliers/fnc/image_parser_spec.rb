require "rails_helper"

RSpec.describe Suppliers::Fnc::ImageParser do
  def parse(name, auxiliary: fnc_auxiliary(name), html: nil)
    page = html ? Suppliers::Fnc::PageDocument.new(html, url: fnc_url(name)) : fnc_page(name)
    described_class.new(page, auxiliary: auxiliary).call
  end

  describe "gallery parsing" do
    it "returns the gallery images of a real page in the supplier's order" do
      result = parse("naruto_in_stock")

      expect(result.images.size).to eq(9)
      expect(result.images.map(&:external_id)).to eq(%w[457079 457080 457081 457082 457083 457084 457085 457086 457087])
      expect(result.images.map(&:position)).to eq((0..8).to_a)
      expect(result.images.map(&:key)).to eq(result.images.map { |image| "bc-21624-#{image.external_id}" })
    end

    it "marks exactly one primary image: the first of the gallery" do
      %w[messmer yagami ruri naruto_in_stock].each do |name|
        images = parse(name).images

        expect(images.count(&:primary)).to eq(1)
        expect(images.first.primary).to be(true)
      end
    end

    it "reads large galleries completely" do
      expect(parse("ruri").images.size).to eq(24)
    end

    it "carries the alt text" do
      expect(parse("messmer").images.map(&:alt_text).uniq).to eq([ "【PRE-ORDER】Singularity Studio Messmer with LED" ])
    end

    it "ignores everything outside the gallery: logo, tracking pixel, related products" do
      page = fnc_page("messmer")
      outside = page.doc.css("img").reject { |img| img.ancestors(".productView-images").any? }
      expect(outside.size).to be > 5

      urls = parse("messmer").images.flat_map { |image| [ image.original_url, image.source_url, image.thumbnail_url ] }
      expect(urls).to all(include("/products/21577/"))
      expect(urls.join(" ")).not_to match(/fnc_logo|facebook\.com|products\/11716|products\/21578/)
    end

    it "drops a gallery item that belongs to another product" do
      html = mutated_fnc_html("messmer") do |doc|
        item = doc.css(".productView-thumbnails [data-image-gallery-item]").last
        %w[href data-image-gallery-new-image-url data-image-gallery-new-image-srcset data-image-gallery-zoom-image-url].each do |name|
          item[name] = item[name].gsub("/products/21577/", "/products/99999/") if item[name]
        end
        item.css("img").each { |img| img.attributes.each_value { |attribute| attribute.value = attribute.value.gsub("/products/21577/", "/products/99999/") } }
      end

      expect(parse("messmer", html: html).images.size).to eq(4)
    end
  end

  describe "highest available resolution" do
    it "uses the CDN's original rendition once it has been verified" do
      image = parse("messmer").images.first

      expect(image.original_url).to eq("https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/21577/455643/_2026-11-30_215318_647__64857.1796046991.jpg?c=2")
      expect(image).to have_attributes(url_origin: "derived_verified", verification_status: "verified", content_type: "image/jpeg", byte_size: 158_634)
    end

    it "otherwise picks the largest rendition printed in the page, not the zoom or thumbnail size" do
      image = parse("messmer", auxiliary: {}).images.first

      expect(image.original_url).to include("/images/stencil/2560w/")
      expect(image.zoom_url).to include("/images/stencil/1280x1280/")
      expect(image.thumbnail_url).to include("/images/stencil/320w/")
      expect(image).to have_attributes(url_origin: "page", verification_status: "unverified")
    end

    it "never exposes an original URL whose check failed" do
      auxiliary = fnc_auxiliary("messmer")
      failed = auxiliary["image_checks"].keys.find { |url| url.include?("/455644/") }
      auxiliary["image_checks"][failed] = { "ok" => false, "status" => 404, "checked_at" => "2026-12-03T17:55:27Z" }
      result = parse("messmer", auxiliary: auxiliary)

      expect(result.images.map(&:url_origin)).to eq(%w[derived_verified page derived_verified derived_verified derived_verified])
      expect(result.images[1].original_url).to include("/images/stencil/2560w/products/21577/455644/")
      expect(result.warnings.map(&:code)).to eq([ "original_image_unverified" ])
      expect(result.warnings.first.severity).to eq("info")
    end

    it "only ever returns URLs that are printed in the page or were verified" do
      html = fnc_fixture("yagami.html")
      verified = fnc_auxiliary("yagami")["image_checks"].select { |_, check| check["ok"] }.keys

      parse("yagami").images.each do |image|
        expect(verified).to include(image.original_url)
        expect(html).to include(image.source_url)
      end
    end

    it "derives an original URL only by swapping the size segment of a CDN URL" do
      url = "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/2560w/products/1/2/a.jpg?c=2"

      expect(described_class.derived_original_url(url)).to eq("https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/1/2/a.jpg?c=2")
      expect(described_class.derived_original_url("https://example.com/photo.jpg")).to be_nil
      expect(described_class.derived_original_url(url.sub("2560w", "original"))).to be_nil
    end
  end

  describe "URL handling" do
    it "preserves the CDN query parameters" do
      urls = parse("ruri").images.flat_map { |image| [ image.original_url, image.source_url, image.zoom_url, image.thumbnail_url ] }

      expect(urls).to all(end_with("?c=2"))
    end

    it "resolves protocol-relative and relative URLs against the page" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css(".productView-thumbnails [data-image-gallery-item]").each do |item|
          item["href"] = item["href"].sub("https://", "//")
          item["data-image-gallery-new-image-url"] = item["data-image-gallery-new-image-url"].sub("https://cdn11.bigcommerce.com", "")
          item.delete("data-image-gallery-new-image-srcset")
          item.css("img").each(&:remove)
        end
      end
      images = parse("messmer", auxiliary: {}, html: html).images

      expect(images.size).to eq(5)
      expect(images.map(&:zoom_url)).to all(start_with("https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/1280x1280/"))
      expect(images.map(&:original_url)).to all(start_with("https://"))
    end

    it "never turns a data: placeholder (or its base64 payload) into an image URL" do
      html = mutated_fnc_html("messmer") do |doc|
        item = doc.css(".productView-thumbnails [data-image-gallery-item]").first
        item.attributes.each_value { |attribute| attribute.value = "data:image/gif;base64,R0lGODlhAQABAAAAACw=" if attribute.value.include?("bigcommerce") }
        item.css("img").each(&:remove)
      end
      images = parse("messmer", html: html).images

      expect(images.size).to eq(4)
      expect(images.map(&:original_url)).to all(include("/images/stencil/original/products/21577/"))
    end

    it "ignores gallery links that do not point at an image" do
      html = mutated_fnc_html("messmer") do |doc|
        item = doc.css(".productView-thumbnails [data-image-gallery-item]").first
        item.attributes.each_value { |attribute| attribute.value = "/cart.php?action=add" if attribute.value.include?("bigcommerce") }
        item.css("img").each(&:remove)
      end

      expect(parse("messmer", html: html).images.size).to eq(4)
    end
  end

  describe "deduplication" do
    it "returns an image once although the page lists it in a dozen sizes" do
      page = fnc_page("messmer")
      printed = page.doc.css(".productView-images").to_html.scan(%r{products/21577/(\d+)/}).flatten

      expect(printed.size).to be > 40
      expect(parse("messmer").images.map(&:external_id)).to eq(printed.uniq)
    end

    it "merges a thumbnail that is rendered twice" do
      html = mutated_fnc_html("messmer") do |doc|
        thumbnail = doc.at_css(".productView-thumbnails .productView-thumbnail")
        thumbnail.add_next_sibling(thumbnail.dup)
      end
      images = parse("messmer", html: html).images

      expect(images.size).to eq(5)
      expect(images.map(&:key).uniq.size).to eq(5)
      expect(images.count(&:primary)).to eq(1)
    end

    it "is idempotent" do
      parser = described_class.new(fnc_page("messmer"), auxiliary: {})

      expect(parser.call.warnings.size).to eq(1)
      expect(parser.call.warnings.size).to eq(1)
      expect(parser.derived_original_urls.size).to eq(5)
    end
  end

  describe "missing galleries" do
    it "falls back to the main image and says so" do
      html = mutated_fnc_html("messmer") { |doc| doc.css(".productView-thumbnails").each(&:remove) }
      result = parse("messmer", auxiliary: {}, html: html)

      expect(result.images.size).to eq(1)
      expect(result.images.first.original_url).to include("/products/21577/455643/")
      expect(result.warnings.map(&:code)).to include("gallery_missing")
    end

    it "reports an error-level warning when the page has no product image at all" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css(".productView-images img, .productView-thumbnails, [data-image-gallery-main] a").each(&:remove)
        doc.css("[data-image-gallery-main]").each { |node| node.delete("data-zoom-image") }
        doc.css("meta[property='og:image'], script[type='application/ld+json']").each(&:remove)
      end
      result = parse("messmer", auxiliary: {}, html: html)

      expect(result.images).to be_empty
      expect(result.warnings.map { |warning| [ warning.code, warning.severity ] }).to eq([ [ "images_missing", "error" ] ])
    end
  end
end
