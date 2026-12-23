module Synchronization
  # When an answer "not found" counts towards NOT_FOUND_THRESHOLD (AGENTS.md,
  # rule 9), in one place: an answer counts only where the one counted
  # before it for the listing came at least GAP earlier, whoever asked: the
  # hourly synchronisation, the daily run, a task by hand or a person's
  # button. So one outage of the supplier, however often a listing is asked
  # during it, does not count as several answers, and a listing counts as
  # gone only where its page was not found over at least GAP times the
  # threshold less one (#110).
  #
  # An answer that does not count changes neither the count nor its moment
  # (products.not_found_counted_at); it is recorded as the listing's last
  # failed reading like any other. A reading that finds the listing, and the
  # catalog showing it, begin the count anew, and the first answer of a
  # count always counts.
  #
  # Whatever reads listings on a schedule or in a batch leaves out a
  # listing whose "not found" would not count yet (countable), so that the
  # supplier is not asked for an answer that changes nothing. What a person
  # asked for stays queued and is read once it would count.
  module NotFoundCount
    # The least time between two answers that count. The issue recommends at
    # least four hours; a longer distance would push the third answer of a
    # listing first not found in the morning into the next day.
    GAP = 4.hours

    module_function

    # Whether a "not found" that comes at `now` counts for the listing.
    def counts?(product, now = Time.current)
      product.consecutive_not_found.zero? || product.not_found_counted_at.nil? || product.not_found_counted_at <= now - GAP
    end

    # A scope of products without those whose "not found" would not count
    # at `now`.
    def countable(scope, now = Time.current)
      scope.where("products.consecutive_not_found = 0 OR products.not_found_counted_at IS NULL OR products.not_found_counted_at <= ?", now - GAP)
    end
  end
end
