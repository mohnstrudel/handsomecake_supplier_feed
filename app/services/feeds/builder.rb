require "builder"

module Feeds
  # Supplementary RSS 2.0 and JSON Feed 1.1 views of newly published products.
  # The REST API remains the primary interface.
  class Builder
    DESCRIPTION_LENGTH = 400

    def initialize(products, title:, home_url:, feed_url:)
      @products = products
      @title = title
      @home_url = home_url
      @feed_url = feed_url
    end

    def rss
      xml = ::Builder::XmlMarkup.new(indent: 2)
      xml.instruct! :xml, version: "1.0", encoding: "UTF-8"
      xml.rss(version: "2.0", "xmlns:atom" => "http://www.w3.org/2005/Atom", "xmlns:media" => "http://search.yahoo.com/mrss/") do
        xml.channel do
          xml.title @title
          xml.link @home_url
          xml.description "Newly discovered supplier products"
          xml.language "en"
          xml.lastBuildDate((@products.first&.published_at || Time.current).utc.rfc2822)
          xml.tag!("atom:link", href: @feed_url, rel: "self", type: "application/rss+xml")

          @products.each do |product|
            image = product.primary_image
            xml.item do
              xml.title product.title
              xml.link product.source_url
              xml.guid guid(product), isPermaLink: "false"
              xml.pubDate product.published_at.utc.rfc2822
              xml.description summary(product)
              xml.source product.supplier.name, url: product.supplier.base_url
              xml.category product.franchise if product.franchise.present?
              if image
                xml.enclosure(url: image.original_url, type: image.content_type.presence || guess_type(image.original_url), length: image.byte_size.to_i)
                xml.tag!("media:content", url: image.original_url, medium: "image")
              end
            end
          end
        end
      end
      xml.target!
    end

    def json
      {
        version: "https://jsonfeed.org/version/1.1",
        title: @title,
        home_page_url: @home_url,
        feed_url: @feed_url,
        items: @products.map do |product|
          {
            id: guid(product),
            url: product.source_url,
            title: product.title,
            summary: summary(product),
            image: product.primary_image&.original_url,
            date_published: product.published_at.utc.iso8601,
            date_modified: product.content_changed_at&.utc&.iso8601,
            authors: [ { name: product.supplier.name, url: product.supplier.base_url } ],
            tags: [ product.franchise, product.studio ].compact.presence
          }.compact
        end
      }
    end

    private

    # Stable across title and URL changes.
    def guid(product)
      "#{product.supplier.slug}:#{product.external_id.presence || "id-#{product.id}"}"
    end

    def summary(product)
      prices = product.variants.filter_map { |variant| variant.full_price && "#{Normalization::Currency.format(variant.full_price)} #{variant.currency}".strip }.uniq
      facts = [
        product.studio, product.character, product.scale, product.availability.tr("_", " "),
        (prices.any? ? "Full price #{prices.join(' / ')}" : nil),
        (product.release_date_raw.present? ? "Release #{product.release_date_raw}" : nil)
      ].compact.join(" · ")
      text = product.description.to_s.tr("\n", " ").squish.truncate(DESCRIPTION_LENGTH)
      [ facts, text ].reject(&:blank?).join(" — ")
    end

    def guess_type(url)
      case File.extname(URI.parse(url).path).downcase
      when ".png" then "image/png"
      when ".webp" then "image/webp"
      when ".gif" then "image/gif"
      else "image/jpeg"
      end
    rescue URI::InvalidURIError
      "image/jpeg"
    end
  end
end
