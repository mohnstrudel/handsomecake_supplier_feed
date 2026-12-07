require "digest"

module Synchronization
  # The *meaningful* content of a product as a plain, comparable structure.
  # Scrape timestamps, warnings and raw payloads are deliberately absent, so a
  # re-scrape that finds nothing new produces an identical state and hash.
  #
  # The stock quantity is absent too: a unit sold at the supplier is not a
  # change of the product, and must not deliver the product to every feed
  # consumer again. Availability (in stock, sold out) is part of the state.
  module ContentState
    ATTRIBUTES = %w[
      original_title studio character franchise product_type scale material description
      features edition_size availability release_date release_date_raw
      dimensions packaging_dimensions
    ].freeze
    VARIANT_ATTRIBUTES = %w[
      name full_price deposit_price remaining_balance currency availability scale installment_plan dimensions
    ].freeze

    module_function

    def from_product(product)
      {
        "attributes" => {
          "original_title" => product.original_title, "studio" => product.studio, "character" => product.character,
          "franchise" => product.franchise, "product_type" => product.product_type, "scale" => product.scale,
          "material" => product.material, "description" => product.description, "features" => Array(product.features),
          "edition_size" => product.edition_size, "availability" => product.availability,
          "release_date" => product.release_date&.iso8601, "release_date_raw" => product.release_date_raw,
          "dimensions" => dimensions(product.dimensions), "packaging_dimensions" => dimensions(product.packaging_dimensions)
        },
        "variants" => product.variants.to_h { |variant|
          [ variant.variant_key, {
            "name" => variant.name, "full_price" => money(variant.full_price), "deposit_price" => money(variant.deposit_price),
            "remaining_balance" => money(variant.remaining_balance), "currency" => variant.currency,
            "availability" => variant.availability, "scale" => variant.scale,
            "installment_plan" => Array(variant.installment_plan), "dimensions" => dimensions(variant.dimensions)
          } ]
        },
        "images" => product.images.map { |image| { "key" => image.image_key, "url" => image.original_url } }
      }
    end

    def from_data(data)
      {
        "attributes" => {
          "original_title" => data.title, "studio" => data.studio, "character" => data.character,
          "franchise" => data.franchise, "product_type" => data.product_type, "scale" => data.scale,
          "material" => data.material, "description" => data.description, "features" => Array(data.features),
          "edition_size" => data.edition_size, "availability" => data.availability,
          "release_date" => data.release_date&.iso8601, "release_date_raw" => data.release_date_raw,
          "dimensions" => dimensions(data.dimensions), "packaging_dimensions" => dimensions(data.packaging_dimensions)
        },
        "variants" => data.variants.to_h { |variant|
          [ variant.key, {
            "name" => variant.name, "full_price" => money(variant.full_price), "deposit_price" => money(variant.deposit_price),
            "remaining_balance" => money(variant.remaining_balance), "currency" => variant.currency,
            "availability" => variant.availability, "scale" => variant.scale,
            "installment_plan" => Array(variant.installment_plan), "dimensions" => dimensions(variant.dimensions)
          } ]
        },
        "images" => data.images.map { |image| { "key" => image.key, "url" => image.original_url } }
      }
    end

    def digest(state)
      Digest::SHA256.hexdigest(JSON.generate(canonical(state)))
    end

    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, inner| [ key.to_s, canonical(inner) ] }
      when Array then value.map { |inner| canonical(inner) }
      else value
      end
    end

    def money(amount)
      Normalization::Currency.format(amount)
    end

    def dimensions(value)
      value.is_a?(Hash) ? value.except("raw") : nil
    end
  end
end
