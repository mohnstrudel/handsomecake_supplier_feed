require "nokogiri"

module Suppliers
  module Fnc
    # Parses one page of https://www.fanaticanimestore.com/shop-all/?sort=newest.
    #
    # Each product card carries BigCommerce's numeric product ID in
    # `data-entity-id`, which is the stable identity used for synchronisation.
    # Pagination follows the page's own "next" link; page numbers are never guessed.
    class CatalogParser
      LISTING_SELECTOR = "#product-listing-container".freeze
      CARD_SELECTOR = "article.card[data-entity-id], article.card[data-product-id]".freeze

      def initialize(html, url:, canonicalizer:)
        @html = html.to_s
        @url = url
        @canonicalizer = canonicalizer
      end

      def call
        doc = Nokogiri::HTML5(@html, max_errors: 0)
        listing = doc.at_css(LISTING_SELECTOR) || doc.at_css("main .productGrid")&.parent
        raise ParseError, "Catalog markup not recognised at #{@url}: no product listing container found" unless listing

        cards = listing.css(CARD_SELECTOR)
        raise EmptyCatalogError, "Catalog page #{@url} lists no products" if cards.empty?

        entries = cards.each_with_index.filter_map { |card, index| entry_for(card, index) }
        if entries.size < (cards.size / 2.0).ceil
          raise ParseError, "Catalog page #{@url}: only #{entries.size} of #{cards.size} product cards could be identified"
        end

        CatalogPage.new(
          url: @url,
          page_number: page_number(doc),
          entries: dedupe(entries),
          next_page_url: next_page_url(doc),
          sort: doc.at_css("select#sort option[selected], select[name='sort'] option[selected]")&.[]("value")
        )
      end

      private

      def entry_for(card, index)
        link = card.at_css(".card-title a[href]") || card.at_css("a.card-figure__link[href]") || card.at_css("a[href]")
        url = link && @canonicalizer.call(absolute(link["href"]))
        external_id = (card["data-entity-id"] || card["data-product-id"]).to_s.strip
        external_id = nil unless external_id.match?(/\A\d+\z/)
        return nil if url.nil? && external_id.nil?
        return nil if url.nil?

        image = card.at_css("img.card-image") || card.at_css(".card-img-container img") || card.at_css("img")
        CatalogEntry.new(
          external_id: external_id,
          title: Normalization::Text.presence(card.at_css(".card-title")&.text) || Normalization::Text.presence(card["data-name"]),
          url: url,
          thumbnail_url: image_url(image),
          position: index,
          raw: {
            "listed_price" => Normalization::Text.presence(card.at_css("[data-product-price-without-tax]")&.text),
            "categories" => card["data-product-category"].to_s.split(",").map { |c| Normalization::Text.squish(c) }.reject(&:empty?),
            "summary" => Normalization::Text.presence(card.at_css(".card-summary")&.text)
          }.compact
        )
      end

      def dedupe(entries)
        entries.uniq(&:identity).each_with_index.map { |entry, index| entry.with(position: index) }
      end

      def image_url(image)
        return nil unless image

        candidate = [ image["data-src"], image["src"] ].find { |value| value.present? && !value.start_with?("data:") }
        url = candidate && absolute(candidate)
        url&.start_with?("https://") ? url : nil
      end

      def next_page_url(doc)
        href = doc.at_css("link[rel='next']")&.[]("href").presence ||
               doc.at_css(".pagination-item--next a[href]")&.[]("href").presence
        href && absolute(href)
      end

      def page_number(doc)
        current = doc.at_css(".pagination-item--current")&.text.to_s[/\d+/]
        (current || @url[/[?&]page=(\d+)/, 1] || 1).to_i
      end

      def absolute(href)
        URI.join(@url, href.to_s.strip).to_s
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
