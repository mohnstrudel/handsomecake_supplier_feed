require "securerandom"

module Pricing
  # The amount added after rounding up, drawn with equal chances. It is
  # drawn once per variant and stored (prepared_variants.price_surcharge_eur);
  # every later calculation for that variant uses the stored value.
  module Surcharge
    module_function

    def draw(random: SecureRandom)
      Rules::SURCHARGES.fetch(random.random_number(Rules::SURCHARGES.size))
    end
  end
end
