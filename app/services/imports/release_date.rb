module Imports
  # The release date the shop shows: the supplier's date plus three months,
  # the time the goods need to arrive.
  #
  #   a day                -> that day plus three calendar months
  #   a month, a quarter,
  #   a half, a year,
  #   a range              -> the end of the month three months after the
  #                           last day of that period
  #   nothing              -> the day of the import plus one year, set once
  #
  # Goods that are in stock at the supplier have been released: they get no
  # date.
  module ReleaseDate
    LEAD_MONTHS = 3
    FALLBACK_MONTHS = 12

    Result = Data.define(:date, :basis)

    module_function

    # current: the prepared product's present [ date, basis ], so that a
    # date that stands in for a missing one does not move with every run.
    def call(product, today:, current: nil)
      return Result.new(date: nil, basis: "in_stock") if product.availability == "in_stock"

      if product.release_date
        exact = product.release_date_precision == "day"
        shifted = product.release_date >> LEAD_MONTHS
        return Result.new(date: exact ? shifted : shifted.end_of_month, basis: exact ? "supplier_date" : "supplier_period")
      end

      current_date, current_basis = current
      return Result.new(date: current_date, basis: "fallback") if current_basis == "fallback" && current_date

      Result.new(date: today >> FALLBACK_MONTHS, basis: "fallback")
    end
  end
end
