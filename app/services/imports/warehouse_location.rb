module Imports
  # Where the goods are, as the shop names it: a pre-order is still being
  # made, goods in stock at the supplier lie in its warehouse in China. Any
  # other availability says nothing about the place.
  module WarehouseLocation
    IN_PRODUCTION = "In Production".freeze
    WAREHOUSE_CHINA = "Warehouse China".freeze
    PREORDER_TITLE = /\bPRE-?ORDER\b/i

    module_function

    def call(product)
      case product.availability
      when "preorder" then IN_PRODUCTION
      when "in_stock" then WAREHOUSE_CHINA
      else IN_PRODUCTION if product.original_title.to_s.match?(PREORDER_TITLE)
      end
    end
  end
end
