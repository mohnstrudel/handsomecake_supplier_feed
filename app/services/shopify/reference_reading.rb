module Shopify
  # The shop's references, read again where they are missing or too old for
  # a plan (owner, 2026-12-11; docs/SHOPIFY.md, "The shop's references").
  # Every push reads them so before it builds its plan, and the scheduled
  # run once, before its dry runs.
  #
  #   Shopify::ReferenceReading.due?(now: Time.current)   # missing, older than ProductPlan::MAX_AGE, or read before the standard category was
  #   reading = Shopify::ReferenceReading.new(client: client).call
  #   reading.read?
  #
  # One reading through Shopify::ReferenceSync, with the client the caller
  # has: queries only, whatever that client may send. The rows are replaced
  # in one transaction or not at all (References.refresh!), and what a
  # reading sets off stays as it is: the shop's franchises enter the
  # directory, and the prepared products that waited for one are looked at
  # again.
  #
  # Nothing is retried: a refusal, a throttle the client could not wait
  # out, an answer it could not use or a list that does not end leave what
  # was stored, and the outcome says why. A message of the
  # client says nothing secret: it is cleaned of the client secret before it
  # is raised.
  class ReferenceReading
    # The step of a push that records the reading (shop_pushes.steps).
    STEP = "references".freeze
    OPERATION = "shop: references".freeze
    TASK = "bin/rails shopify:references".freeze
    AGAIN = "Nothing stored was changed, and nothing is retried: the next push reads them, or #{TASK}.".freeze
    NOT_CONFIGURED = "They cannot be read: Shopify is not configured (SHOPIFY_SHOP_DOMAIN and the app's credentials).".freeze
    # A reading that went through and stored nothing: the shop's answer was empty.
    FOUND_NONE = "Reading them just now found none: the shop's answer named no location, sales channel or language.".freeze

    # code: read, failed, broke, not_configured, not_permitted.
    # sentence: what became of it, for a person: what a plan says after the
    #   age of references that are still missing or too old, and the error
    #   of a push's step where it did not go through. nil where it went
    #   through and left them fresh.
    # sync: the Shopify::ReferenceSync::Result of a reading that went through.
    # error: what a reading that did not go through raised.
    # before: when the references it set out to replace were read (nil: never).
    Outcome = Data.define(:code, :sentence, :sync, :error, :before) do
      def read? = code == "read"
      def counts = sync&.reading&.counts.to_h

      # What a push records: counts and times, never a name of the shop's.
      def about
        franchises = sync&.franchises
        {
          "outcome" => code, "read_at" => sync&.reading&.read_at&.utc&.iso8601, "before" => before&.utc&.iso8601, "counts" => (counts if read?),
          "franchises" => franchises && { "linked" => franchises.linked, "created" => franchises.created }, "products_refreshed" => sync&.products_refreshed,
          "error" => error&.class&.name
        }.compact
      end

      def errors = read? ? [] : [ { "message" => sentence } ]
    end

    # Whether a plan would refuse the references now (ProductPlan::MAX_AGE),
    # or will have once margin has passed. A reading stored before the
    # standard category was looked for (#58) is refused as well, and so read
    # again once; a reading that looked and found nothing is not: it would
    # find nothing the next time either (ProductPlan#standard_category).
    def self.due?(now:, margin: 0.seconds)
      read_at = References.read_at
      read_at.nil? || read_at < now - (ProductPlan::MAX_AGE - margin) || !References.standard_category_searched?
    end

    # may_read: what may keep the caller from reading now (the scheduled
    # run, which reads them once): a sentence why not, or nil.
    def initialize(client:, now: Time.current, may_read: nil)
      @client = client
      @now = now
      @may_read = may_read
    end

    def call
      before = References.read_at
      sentence = @may_read&.call
      return outcome("not_permitted", sentence, before: before) if sentence

      sync = ReferenceSync.call(client: @client, now: @now)
      outcome("read", (FOUND_NONE if self.class.due?(now: @now)), sync: sync, before: before)
    rescue NotConfiguredError => e
      # The client refuses before anything is sent.
      outcome("not_configured", NOT_CONFIGURED, error: e, before: before)
    rescue Shopify::Error => e
      not_read("failed", "Reading them just now failed: #{e.message.squish.delete_suffix('.').truncate(300)} (#{e.class.name}).", e, before)
    rescue StandardError => e
      # Not the shop's answer: the database, or another reading at the same
      # moment that stored a row first. Where it broke off the replacing of
      # the rows, their transaction is rolled back whole; the caller decides
      # whether to go on (a push does, the scheduled run fails).
      EventLog.error("shopify.references_read_failed", error: e.class.name)
      not_read("broke", "Reading them just now broke off (#{e.class.name}).", e, before)
    end

    private

    def outcome(code, sentence, sync: nil, error: nil, before: nil) = Outcome.new(code: code, sentence: sentence, sync: sync, error: error, before: before)

    # What a reading that did not go through leaves. Another reading may
    # have gone through meanwhile, or this one before what followed it
    # broke: the plan then rests on what is stored now.
    def not_read(code, reason, error, before)
      unless self.class.due?(now: @now)
        return outcome(code, "#{reason} The references stored now were read at #{References.read_at.utc.iso8601}: the plan rests on them.", error: error, before: before)
      end

      outcome(code, "#{reason} #{AGAIN}", error: error, before: before)
    end
  end
end
