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
      ANY_CARD_SELECTOR = "article.card".freeze
      # What kind of listing a card is: the marker its title begins with,
      # where the card's category says the same and not the other kind too.
      # It says nothing about whether the listing can be bought.
      KINDS = {
        "pre_order" => { marker: /\A【PRE-ORDER】/i, category: "shop all/pre-order" },
        "in_stock" => { marker: /\A【IN-STOCK】/i, category: "shop all/in-stock" }
      }.freeze
      # The word on the card's button, as the recorded pages show the three.
      # "Choose Options" does not say whether the listing can be bought: that
      # depends on the option.
      BUTTONS = { "add to cart" => "add_to_cart", "choose options" => "choose_options", "out of stock" => "out_of_stock" }.freeze
      BUTTON_SELECTOR = ".card-btn a.card-figcaption-button".freeze
      COUNT = /\AShowing (?<first>\d+) to (?<last>\d+) of (?<total>\d+)\z/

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

        read = cards.each_with_index.filter_map { |card, index| entry_for(card, index) }
        entries, unlinked = read.partition(&:url)
        if entries.size < (cards.size / 2.0).ceil
          raise ParseError, "Catalog page #{@url}: only #{entries.size} of #{cards.size} product cards could be identified"
        end

        CatalogPage.new(
          url: @url,
          page_number: page_number(doc),
          entries: dedupe(entries),
          next_page_url: next_page_url(doc),
          sort: doc.at_css("select#sort option[selected], select[name='sort'] option[selected]")&.[]("value"),
          stated: stated(doc),
          unlinked: dedupe(unlinked),
          # A card without the ID's attribute is a card all the same.
          unread: listing.css(ANY_CARD_SELECTOR).size - read.size
        )
      end

      private

      def entry_for(card, index)
        link = card.at_css(".card-title a[href]") || card.at_css("a.card-figure__link[href]") || card.at_css("a[href]")
        url = link && @canonicalizer.call(absolute(link["href"]))
        external_id = (card["data-entity-id"] || card["data-product-id"]).to_s.strip
        external_id = nil unless external_id.match?(/\A\d+\z/)
        # Neither a listing's address nor an ID: nothing says which listing
        # the card is of. With an ID alone it is no entry (the synchronisation
        # reads a listing by its address), and the page hands it on apart.
        return nil if url.nil? && external_id.nil?

        image = card.at_css("img.card-image") || card.at_css(".card-img-container img") || card.at_css("img")
        title = Normalization::Text.presence(card.at_css(".card-title")&.text) || Normalization::Text.presence(card["data-name"])
        categories = card["data-product-category"].to_s.split(",").map { |c| Normalization::Text.squish(c) }.reject(&:empty?)
        CatalogEntry.new(
          external_id: external_id,
          title: title,
          url: url,
          thumbnail_url: image_url(image),
          position: index,
          raw: {
            "listed_price" => Normalization::Text.presence(card.at_css("[data-product-price-without-tax]")&.text),
            "categories" => categories,
            "summary" => Normalization::Text.presence(card.at_css(".card-summary")&.text),
            "kind" => kind(title, categories),
            "button" => BUTTONS[Normalization::Text.squish(card.at_css(BUTTON_SELECTOR)&.text.to_s).downcase]
          }.compact
        )
      end

      # nil where the title has no marker, the category does not confirm it,
      # or the card is in the category of the other kind as well.
      def kind(title, categories)
        listed = categories.map(&:downcase)
        marked = KINDS.select { |_, rule| title.to_s.match?(rule[:marker]) }.keys
        confirmed = KINDS.select { |_, rule| listed.include?(rule[:category]) }.keys
        marked.one? && marked == confirmed ? marked.first : nil
      end

      # "Showing 21 to 40 of 5767", where the page says it in these words.
      def stated(doc)
        match = COUNT.match(Normalization::Text.squish(doc.at_css(".pagination-count")&.text.to_s))
        return nil unless match

        count = CatalogCount.new(first: match[:first].to_i, last: match[:last].to_i, total: match[:total].to_i)
        count if count.first.between?(1, count.last) && count.last <= count.total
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
