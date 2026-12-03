module Suppliers
  # Maps the `suppliers.adapter` column to an adapter class. Adding a supplier
  # means: write an adapter, register it here, create a Supplier row.
  module Registry
    ADAPTERS = {
      "fnc" => "Suppliers::Fnc::Adapter"
    }.freeze

    module_function

    def adapter_class(key)
      class_name = ADAPTERS[key.to_s] or raise UnknownAdapterError, "No adapter registered for #{key.inspect}"
      class_name.constantize
    end

    def build(supplier, **options)
      adapter_class(supplier.adapter).new(supplier, **options)
    end

    def known?(key) = ADAPTERS.key?(key.to_s)

    # Finds the active supplier whose adapter recognises `url` as a product URL.
    # Returns [supplier, canonical_url] or raises UnsupportedUrlError.
    def resolve_product_url(url)
      Supplier.active.order(:id).each do |supplier|
        next unless known?(supplier.adapter)

        klass = adapter_class(supplier.adapter)
        canonical = klass.canonical_product_url(supplier, url)
        return [ supplier, canonical ] if canonical
      end

      raise UnsupportedUrlError, "The URL does not belong to a product page of a supported, active supplier."
    end
  end
end
