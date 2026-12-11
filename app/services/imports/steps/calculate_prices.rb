module Imports
  module Steps
    # The price and the cost of every variant on offer (Pricing::Calculator).
    #
    # The step runs again only when a basis changes: a new exchange rate or
    # a new run alone never reprices anything. When it does run again, a
    # price only ever goes up; the cost follows the supplier's price in both
    # directions. A price a person set is not touched.
    #
    # From 1000 USD on the rules name no shipping (owner, 2026-12-11): the
    # cost is the purchase price plus the shipping a person entered, and the
    # variant is reported until there is one. What a person entered stays as
    # it was, also while the supplier's price is one a tier covers; then the
    # tier counts, and a note says so.
    class CalculatePrices < Base
      step "pricing"
      requires "variants"

      def input
        {
          "variants" => active.map { |variant|
            entry = { "key" => variant.variant_key, "basis" => variant.supplier_price_usd, "manual" => (variant.price_eur if variant.locked?("price_eur")) }
            # Only where a person entered a shipping: the input of every other
            # variant is what it was before there was one to enter.
            entry["shipping"] = variant.entered_shipping unless variant.entered_shipping.nil?
            entry
          }
        }
      end

      def call
        rate = active.any?(&:supplier_price_usd) ? current_rate : nil
        review = []
        notes = []

        PreparedVariant.transaction do
          active.each { |variant| price(variant, rate, review, notes) }
        end

        outcome(
          details: { "usd_per_eur" => rate&.rate&.to_s("F"), "rate_date" => rate&.rate_date&.iso8601, "priced" => active.count(&:priced?) },
          review: review, notes: notes
        )
      end

      private

      def active = prepared.variants.select(&:active?)

      def current_rate
        ::Pricing::ExchangeRates.current!(now: context.now)
      rescue ::Pricing::NoRateError => e
        raise Blocked.new("no_exchange_rate", e.message)
      end

      def price(variant, rate, review, notes)
        manual = variant.locked?("price_eur")
        entered = entered_shipping(variant)
        # Drawn once per variant, before the first calculation, and kept.
        variant.price_surcharge_eur ||= ::Pricing::Surcharge.draw(random: context.random)

        if variant.supplier_price_usd.nil?
          variant.price_status = manual ? "manual" : "unavailable"
          return variant.save!
        end

        quote = ::Pricing::Calculator.call(
          full_price_usd: variant.supplier_price_usd, usd_per_eur: rate.rate, surcharge_eur: variant.price_surcharge_eur, manual_shipping_cost_eur: entered
        )
        variant.assign_attributes(
          usd_per_eur: rate.rate, exchange_rate_date: rate.rate_date, exchange_rate_source: rate.source,
          purchase_price_eur: quote.purchase_price_eur, shipping_cost_eur: quote.shipping_cost_eur, shipping_cost_basis: quote.shipping_cost_basis,
          gross_price_eur: quote.gross_price_eur, cost_per_item_eur: quote.cost_per_item_eur, pricing_rules_version: quote.rules_version, priced_at: context.now
        )

        if manual
          variant.price_status = "manual"
        elsif quote.priced?
          take(variant, quote, notes)
        else
          variant.price_status = "manual_required"
          review << reason("manual_price_required", "#{variant.name}: #{variant.supplier_price_usd.to_s('F')} USD at the supplier; from #{::Pricing::Rules::MANUAL_FROM_USD} USD on a person sets the price.")
        end
        shipping(variant, quote, entered, review, notes)
        variant.save!
      end

      # The shipping a person entered, while it is theirs. One a person
      # handed back is emptied here: the step that owns a field writes it
      # again, and nothing but a person ever fills this one.
      def entered_shipping(variant)
        variant.prepare("derived", manual_shipping_cost_eur: nil) unless variant.locked?("manual_shipping_cost_eur")
        variant.entered_shipping
      end

      def shipping(variant, quote, entered, review, notes)
        usd = "#{variant.supplier_price_usd.to_s('F')} USD"
        if quote.status == :manual_price && quote.shipping_cost_eur.nil?
          review << reason(
            "shipping_cost_required",
            "#{variant.name}: #{usd} at the supplier; from #{::Pricing::Rules::MANUAL_FROM_USD} USD on the price rules name no shipping. " \
            "Enter the shipping cost in EUR: the cost per item is the purchase price plus it."
          )
        elsif entered && quote.shipping_cost_basis == "rules"
          notes << reason(
            "manual_shipping_unused",
            "#{variant.name}: #{usd} at the supplier, and for that the price rules name the shipping (#{eur(quote.shipping_cost_eur)}). " \
            "The shipping cost a person entered (#{eur(entered)}) is kept and counts again from #{::Pricing::Rules::MANUAL_FROM_USD} USD on."
          )
        end
      end

      def take(variant, quote, notes)
        if variant.price_status == "calculated" && variant.price_eur && quote.price_eur <= variant.price_eur
          if quote.price_eur < variant.price_eur
            notes << reason("price_kept", "#{variant.name}: the calculation gives #{quote.price_eur.to_i} EUR; the price stays at #{variant.price_eur.to_i} EUR.")
          end
        else
          variant.prepare("derived", price_eur: quote.price_eur)
        end
        variant.price_status = "calculated"
      end

      # "350.00 EUR", from a decimal and without a Float.
      def eur(amount)
        whole, fraction = amount.round(2).to_s("F").split(".")
        "#{whole}.#{fraction.ljust(2, '0')} EUR"
      end
    end
  end
end
