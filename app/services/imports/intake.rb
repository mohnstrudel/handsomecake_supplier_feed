require "digest"

module Imports
  # Takes a supplier's listing into the import: it gets its prepared
  # product, exactly once. The import key is the product's identity from
  # here on; a unique index on it makes a second prepared product for the
  # same listing impossible, whoever asks and however often.
  module Intake
    module_function

    def call(product)
      raise Error, "Product #{product.id} has not been extracted yet." unless product.published?

      linked(product) || create(product)
    end

    def linked(product)
      PreparedProduct.joins(:sources).where(prepared_product_sources: { product_id: product.id }).order(:id).first
    end

    def create(product)
      key = import_key(product)
      PreparedProduct.transaction(requires_new: true) do
        prepared = PreparedProduct.find_or_create_by!(import_key: key)
        # A prepared product whose listing row was replaced gets its source back.
        role = prepared.sources.exists?(role: "primary") ? "alias" : "primary"
        prepared.sources.create!(product: product, role: role, source_url: product.source_url)
        EventLog.info("import.intake", prepared_product: prepared.id, product: product.id, import_key: key)
        prepared
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      linked(product) || raise
    end

    # The supplier's own ID where it has one: it survives a change of the URL.
    def import_key(product)
      slug = product.supplier.slug
      return "#{slug}:#{product.external_id}" if product.external_id.present?

      "#{slug}:url:#{Digest::SHA256.hexdigest(product.source_url)[0, 20]}"
    end
  end
end
