module Imports
  module Automation
    # The third place a client that may write is built (AGENTS.md): the
    # scheduled run, for one product at a time, for one of the four things
    # the owner released, each under its own release:
    #
    # * draft: the creation of a new product as a draft, in the stages drafts
    #   and activate (#28), for Drafts;
    # * stock: a maintenance run of the stock, and of "Released in China" for
    #   goods that arrived (owner, 2026-12-29, #168), under
    #   IMPORT_AUTOMATION_STOCK in a stage that runs (#30, part 1), for
    #   Maintenances, with a Seal client that reads: it sends Seal nothing;
    # * prices: a maintenance run that leaves the stock and writes the prices,
    #   the cost, the discounts a person entered and a warehouse location a
    #   person set (owner, 2026-12-16, #30, decisions B and E), under
    #   IMPORT_AUTOMATION_PRICES where the stock is released too, for Prices,
    #   with a Seal client that reads;
    # * activation: the status ACTIVE of a draft the scheduled run created,
    #   in the stage activate (owner, 2026-12-17, #29), for Activations,
    #   with a Seal client that reads.
    #
    # Who is the scheduled run (BY); which product is the one whose dry run
    # the run has just made, and that dry run's product; which shop is
    # IMPORT_AUTOMATION_SHOP, which must be the configured domain. All three
    # come from Shopify::WriteConfirmation, and the release is read again
    # for every write. Never a replacement of SKUs or a completion, and a price
    # by `prices` alone: a stock run is told to leave the values (values:
    # false), a run of the prices to leave the stock, and an activation sends
    # the status alone (Shopify::Push refuses it with a maintenance run, and
    # on a dry run of another kind).
    #
    # The write is Shopify::Push as it is, told which dry run it rests on
    # (confirms:), so that the push checks it again under the product's lock
    # (Shopify::Preview) and sends nothing but what the dry run showed. It
    # reads no listing: the dry run did (NO_LISTING, NO_READING).
    #
    # A draft of a studio the shop lacks brings the studio's entry with it
    # (owner, 2026-12-27, #159: "Ja, Automatik soll fehlende Studios selbst
    # anlegen"), and no other kind of entry. Right before the entry is
    # created, the shop's studios are read anew: one that is the studio, or
    # may be, blocks the write (studio_in_shop), and so does a reading that
    # failed or did not end.
    class Writer
      # What each kind of write needs the owner to have released, read at
      # the moment of the write.
      RELEASES = { draft: -> { FeedSettings.import_automation_creates_drafts? }, stock: -> { FeedSettings.import_automation_keeps_stock? },
                   prices: -> { FeedSettings.import_automation_keeps_prices? }, activation: -> { FeedSettings.import_automation_activates? } }.freeze
      # What the write's plan says where a listing became too old for the
      # starting stock after the dry run: the write asks the supplier nothing.
      NO_READING = "The scheduled run's write reads no listing: its dry run did, and the next run reads it again.".freeze
      # The write of the stock reads no listing for a refill either.
      NO_LISTING = ->(_ids) { [] }

      # The client of the latest write, which notes the first error a
      # request of it ended in; nil where nothing was sent.
      attr_reader :client

      def initialize(now:)
        @now = now
      end

      # Creates the product as a draft, on the run's own dry run.
      def draft(prepared, preview) = write(:draft, prepared, preview)

      # Writes the stock of the product, and the warehouse location of goods
      # that arrived, on the run's own maintenance dry run.
      def stock(prepared, preview) = write(:stock, prepared, preview)

      # Writes the prices, the cost, the discounts and a warehouse location a
      # person set, and no stock, on the run's own dry run of the prices.
      def prices(prepared, preview, ends_alone: false) = write(:prices, prepared, preview, ends_alone: ends_alone)

      # Activates the draft, on the run's own activation dry run.
      def activation(prepared, preview) = write(:activation, prepared, preview)

      private

      # The only lines of the scheduled run that build a writing client.
      def write(kind, prepared, preview, ends_alone: false)
        @client = nil
        confirmation = Shopify::WriteConfirmation.new(by: BY, products: [ prepared.id ] & [ preview.prepared_product_id ], shop: FeedSettings.import_automation_shop)
        # The third place a client that may write is built (AGENTS.md): for this product only, for what the owner released.
        confirmed = RELEASES.fetch(kind).call && confirmation.confirmed?
        return unconfirmed(prepared, confirmation) unless confirmed

        # A maintenance run whose dry run went without the shop's products goes without them too: it writes what the dry run showed.
        @client = DryRuns::Watch.new(Shopify::Client.new(allow_mutations: confirmed), unread: preview.shop_not_read?)
        seal = kind == :draft ? Seal::Client.new(allow_writes: confirmed) : Seal::Client.new
        Shopify::Push.new(by: BY, client: @client, seal: seal, write: confirmed, maintain: %i[stock prices].include?(kind), activate: kind == :activation,
                          values: kind == :prices ? (ends_alone ? Shopify::Maintenance::ENDS_ALONE : Shopify::Maintenance::BY_ITSELF) : false, now: @now,
                          supplier_reader: NO_LISTING,
                          may_read: ->(_ids) { NO_READING }, may_read_references: -> { DryRuns::NO_REFERENCE_READING },
                          may_create_entry: method(:studio_in_shop)).call(prepared, confirms: preview)
      end

      # Why the studio's entry is not created, or nil. entry: { "type", "name" };
      # sent: whether this write has sent a change before. While it has not,
      # an error of the shop here leaves nothing in doubt: the write is
      # blocked, not failed. That is why the reading goes past the client
      # that notes errors (DryRuns::Watch), which would make the attempt a
      # failed one, end the day's drafts and hold back a person's push.
      def studio_in_shop(entry, sent:)
        found = Shopify::StudioCheck.call(client: @client.__getobj__, type: entry["type"], name: entry["name"], now: @now.call)
        "The shop has #{found.map { |name| "\"#{name}\"" }.join(', ')}, read right before \"#{entry['name']}\" was to be created. Nothing was sent." if found.any?
      rescue Shopify::EntryReading::Incomplete => e
        "The shop's list of studios #{e.message}: \"#{entry['name']}\" was not created. Nothing was sent."
      rescue Shopify::Error => e
        raise if sent

        "The shop's studios could not be read (#{e.message.to_s.chomp('.')}): \"#{entry['name']}\" was not created. Nothing was sent."
      end

      # Nothing is sent, not even a query.
      def unconfirmed(prepared, confirmation)
        detail = case confirmation.missing
        when :products then "The dry run is of another product. Nothing was sent."
        when :shop then "IMPORT_AUTOMATION_SHOP does not name the configured shop. Nothing was sent."
        else "The write was not confirmed. Nothing was sent."
        end
        ShopPush.refused!(prepared, by: BY, dry_run: false, code: "push_not_confirmed", detail: detail, now: @now.call)
      end
    end
  end
end
