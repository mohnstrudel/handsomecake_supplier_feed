module Suppliers
  # Contract every supplier integration implements. The synchronisation layer
  # only ever talks to this interface, so adding a supplier never requires
  # changes to the synchronisation code.
  #
  # Network access happens exclusively in #discover_products and
  # #fetch_product_source (through Http::Client). Everything else is a pure,
  # deterministic transformation of already-fetched content, which is what makes
  # "re-run the parser" possible without contacting the supplier.
  class BaseAdapter
    attr_reader :supplier, :http

    def initialize(supplier, http: nil, on_request: nil)
      @supplier = supplier
      @http = http || Http::Client.for_supplier(supplier, on_request: on_request)
    end

    # Returns the canonical product URL if `url` is a product URL of this
    # supplier, otherwise nil. Must not perform network access.
    def self.canonical_product_url(_supplier, _url)
      raise NotImplementedError
    end

    # --- Discovery ---------------------------------------------------------

    # URL of the newest-first catalog page where a scan starts.
    def catalog_start_url
      raise NotImplementedError
    end

    # Fetches one catalog page. Returns Suppliers::CatalogPage and raises
    # Suppliers::ParseError / EmptyCatalogError for malformed or empty pages.
    def discover_products(page_url)
      raise NotImplementedError
    end

    def parse_catalog_page(_body, url:)
      raise NotImplementedError
    end

    # --- Product details ---------------------------------------------------

    # Fetches everything needed to parse one product. `previous` is the
    # auxiliary data of the last snapshot so adapters can avoid repeat requests.
    # Returns Suppliers::ProductSource.
    def fetch_product_source(_url, previous: nil)
      raise NotImplementedError
    end

    # Parses a ProductSource into normalised Suppliers::ProductData.
    def parse_product(_source)
      raise NotImplementedError
    end

    def fetch_product_details(url, previous: nil)
      parse_product(fetch_product_source(url, previous: previous))
    end

    # --- Fine-grained extraction (building blocks of #parse_product) -------

    # Supplier-specific stable product ID, or nil.
    def extract_external_id(_source)
      raise NotImplementedError
    end

    # Array of Suppliers::VariantData including prices.
    def extract_variants(_source)
      raise NotImplementedError
    end

    # { variant_key => { full_price:, deposit_price:, remaining_balance:, currency: } }
    def extract_prices(source)
      extract_variants(source).to_h do |variant|
        [ variant.key, { full_price: variant.full_price, deposit_price: variant.deposit_price,
                         remaining_balance: variant.remaining_balance, currency: variant.currency } ]
      end
    end

    # Array of Suppliers::ImageData in gallery order.
    def extract_images(_source)
      raise NotImplementedError
    end

    # One of Normalization::Availability::VALUES.
    def detect_availability(_source)
      raise NotImplementedError
    end

    # Supplier raw attribute hash -> normalised attribute hash.
    def normalize(_raw_attributes)
      raise NotImplementedError
    end

    # When the picture behind an address was uploaded, where the address of
    # one of the listing's own pictures says so; nil where it does not, and
    # for a supplier whose addresses say nothing. Pure, no request, and
    # never a guess (Synchronization::FirstPicture).
    def self.picture_uploaded_at(_url, external_id:, now: Time.current) = nil

    # --- The import layer -------------------------------------------------

    # Lines the supplier writes into every description and that say nothing
    # about the product: patterns a whole description line is matched
    # against. The import layer leaves them out of what a model is shown
    # (Imports::ListingDescription); the stored description keeps them, so
    # the feed delivers what the supplier wrote. Pure, no request.
    def self.description_boilerplate = []

    # --- Helpers -------------------------------------------------------------

    def canonical_product_url(url)
      self.class.canonical_product_url(supplier, url)
    end

    def setting(key, default = nil)
      supplier.setting(key, default)
    end
  end
end
