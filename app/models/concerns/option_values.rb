# For a variant of the shop with its options as the shop's reading kept them:
# [ { "name" => "Version", "value" => "Regular" }, … ].
module OptionValues
  # "Regular / 1:6"; nil for the one variant of a product without options
  # (the shop names it "Default Title").
  def option_values
    values = options.filter_map { |option| option["value"] }
    values.join(" / ") unless values == [ Shopify::ProductState::DEFAULT_VALUE ] || values.empty?
  end
end
