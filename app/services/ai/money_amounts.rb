module Ai
  # Money amounts in a text a model wrote: a currency sign or a currency
  # code right before or after a number ("$599", "US$ 1,299.00", "599 USD",
  # "49,90 €", "EUR49"). A description must carry no price: the shop shows
  # prices elsewhere, and a description is not written again when a price
  # changes. The prompt's rule against prices is one a person may edit
  # (DescriptionInstruction), so code looks at every answer
  # (Ai::Tasks::WriteCopy) and a person at what it finds.
  #
  # A number alone is no amount: a scale ("1/4", "1:6"), a version ("2.0"),
  # a year, a count, a percentage. Neither is a sign or a code without a
  # number beside it ("Ke$ha"), nor a word that only begins like a code
  # ("EURO 2024"). Codes count in capitals only. Not looked for: amounts in
  # words ("fifty dollars"), and CNY, which also stands for Chinese New Year
  # ("CNY 2025 edition").
  module MoneyAmounts
    SIGNS = "$€£¥₩₹₽₺₫₱฿₪₴₦¢＄￥￡￦".freeze
    CODES = %w[USD EUR GBP JPY RMB HKD TWD NTD KRW AUD NZD SGD CHF].freeze
    # Digits with the separators of a price: 599, 1,299.00, 1.299,00, 1'299.
    NUMBER = /\d(?:[\d.,'’]*\d)?/
    # A sign with the country it may carry (US$, HK$, NT$), or a code.
    CURRENCY = /(?:(?<![[:alpha:]])[A-Z]{1,3})?[#{Regexp.escape(SIGNS)}]|(?<![[:alpha:]])(?:#{CODES.join('|')})(?![[:alpha:]])/
    AMOUNT = /#{CURRENCY}[[:space:]]?#{NUMBER}|#{NUMBER}[[:space:]]?#{CURRENCY}/

    module_function

    # The amounts in a text, in the order they appear.
    def find(text) = text.to_s.scan(AMOUNT)

    # copy: { "heading", "paragraph", "features" }. [[where, amount], ...]
    # in the order of the description: heading, paragraph, features.
    def in_copy(copy)
      copy = copy.to_h
      parts = [ [ "the heading", copy["heading"] ], [ "the paragraph", copy["paragraph"] ] ] +
              Array(copy["features"]).each_with_index.map { |feature, index| [ "feature #{index + 1}", feature ] }
      parts.flat_map { |where, text| find(text).map { |amount| [ where, amount ] } }
    end
  end
end
