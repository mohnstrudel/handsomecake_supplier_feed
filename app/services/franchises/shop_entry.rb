module Franchises
  # Gives a franchise a person confirmed its entry in the shop, or links the
  # entry the shop has (#115; owner, 2026-12-23: "nach dem Confirm soll ein
  # Push an Shopify erfolgen"; docs/SHOPIFY.md, "A franchise's entry").
  #
  #   result = entry.call(franchise, shown: ids)   # entry: built with the job's client
  #   result.status   # created, linked, similar, blocked, refused, failed, unknown
  #
  # FranchisePushJob calls it and nothing else does, with the client it
  # built for one confirmed request. Under the lock of all such creations,
  # in this order:
  #
  # 1. The franchise as it stands now (confirmed, without an entry); the
  #    type of the shop's franchise entries, from the stored references;
  #    the scopes the shop granted; the type's definition. A type that
  #    requires more than a name gets nothing sent.
  # 2. Every entry of the type, read anew to the last page. A reading that
  #    fails or does not end creates nothing.
  # 3. An entry of the franchise's name, official name or a known spelling
  #    is linked, never created again; several of them stop. A similar
  #    entry the page had not shown stops as well (Franchises::Similarity).
  # 4. metaobjectCreate, once, with the name alone. No other mutation.
  # 5. At once the link (franchises.shopify_metaobject_id) and the row of
  #    the stored references, so that the next plan finds the entry.
  # 6. The entry read back by its ID: "created" only where the shop shows
  #    it with that name.
  #
  # Nothing is sent a second time, here or by the job: a creation whose
  # outcome is not known ends as "unknown", and the next attempt, which a
  # person asks for, begins again with the reading of step 2.
  class ShopEntry
    # similar: the similar entries this run's reading found ([{ "id", "name" }]).
    Result = Data.define(:status, :detail, :shopify_metaobject_id, :similar, :steps)

    PAGE = 250
    PAGE_LIMIT = 40
    ID = %r{\Agid://shopify/Metaobject/\d+\z}
    BUSY = "Another franchise's entry is being created right now. Nothing was sent: try again in a moment.".freeze
    NO_TYPE = "The stored references of the shop name no kind of entry for franchises (hsmc_meta.franchise): read the shop's entries again. Nothing was sent.".freeze
    NOTHING_SENT = "Nothing was sent.".freeze
    LOOK = "Look in Shopify (Content, Metaobjects) before anything else; another attempt reads the shop first and links the entry where it is there.".freeze
    # Errors of a request the shop says it did not carry out: a refused
    # token, a missing permission, a throttle it did not wait out.
    NOT_CARRIED_OUT = [ Shopify::AuthenticationError, Shopify::AccessDeniedError, Shopify::ThrottledError, Shopify::ReadOnlyError, Shopify::NotConfiguredError ].freeze

    # A reading of the type's entries that did not reach its last page.
    class Incomplete < StandardError; end

    def self.result(status, detail, id: nil, similar: [], steps: []) = Result.new(status: status, detail: detail, shopify_metaobject_id: id, similar: similar, steps: steps)

    def initialize(client:, directory: Directory.new, now: -> { Time.current })
      @client = client
      @directory = directory
      @now = now
      @steps = []
      @sent = false
    end

    # Whether the creation left this process: after that, an error says
    # nothing about what the shop did.
    def sent? = @sent

    # shown: the IDs of the shop's similar entries the page named beside
    # the button the person pressed.
    def call(franchise, shown: [])
      Lock.with_entries do |acquired|
        next result("blocked", BUSY) unless acquired

        run(Franchise.includes(:aliases).find(franchise.id), Array(shown).map(&:to_s))
      end
    end

    private

    def run(franchise, shown)
      return result("blocked", "\"#{franchise.name}\" is not confirmed. #{NOTHING_SENT}") unless franchise.confirmed?
      return result("blocked", "\"#{franchise.name}\" has its entry in the shop already (#{franchise.shopify_metaobject_id}). #{NOTHING_SENT}") if franchise.shopify_metaobject_id.present?

      type = Shopify::References.new.franchise_type or return result("blocked", NO_TYPE)
      missing = missing_scopes
      return result("blocked", "The shop has not granted the app #{missing.join(', ')}: release a version of the app with it and approve it in the shop. #{NOTHING_SENT}") if missing.any?

      definition = definition_of(type)
      more = more_than_a_name(definition)
      return result("blocked", "A #{type} entry needs more than a name (#{more}): create \"#{franchise.name}\" in Shopify (Content, Metaobjects), then read the shop's entries again. #{NOTHING_SENT}") if more

      entries = read_entries(type)
      same = entries.select { |entry| names_of(franchise).any? { |name| Similarity.same?(name, entry["name"]) } }
      return several(franchise, same) if same.many?
      return link(franchise, same.first, type) if same.one?

      similar = entries.select { |entry| [ franchise.name, franchise.official_name ].compact.any? { |name| Similarity.similar?(name, entry["name"]) } }
      unseen = similar.reject { |entry| shown.include?(entry["id"]) }
      return not_shown(franchise, unseen, similar) if unseen.any?

      create(franchise, type, definition, similar)
    rescue Incomplete => e
      result("failed", "#{e.message} #{NOTHING_SENT}")
    rescue Shopify::Error => e
      raise if @sent

      result("failed", "Reading the shop failed: #{clean(e)} #{NOTHING_SENT}")
    end

    # --- what is read first ---------------------------------------------------

    def missing_scopes
      granted = Array(@client.query(Shopify::Mutations::GRANTED_SCOPES).data.dig("currentAppInstallation", "accessScopes")).map { |scope| scope["handle"] }
      missing = Shopify::Scopes.missing(Shopify::Scopes::OPTIONAL, granted)
      step("scopes", missing.empty? ? "ok" : "blocked", operation: "PushScopes", about: { "missing" => missing }.reject { |_key, value| value.empty? })
      missing
    end

    def definition_of(type)
      definition = @client.query(Shopify::Mutations::ENTRY_TYPE, { "type" => type }).data["metaobjectDefinitionByType"].to_h
      step("definition", more_than_a_name(definition) ? "blocked" : "ok", operation: "PushEntryType", variables: { "type" => type }, about: { "required" => required(definition) })
      definition
    end

    def required(definition) = Array(definition["fieldDefinitions"]).select { |field| field["required"] }.map { |field| field["key"] }

    # What a new entry would need besides its name, in words; nil where a
    # name is enough.
    def more_than_a_name(definition)
      return "the shop names no such kind of entry, or no field for its name" if definition["displayNameKey"].blank?

      (required(definition) - [ definition["displayNameKey"] ]).presence&.then { |keys| "required: #{keys.join(', ')}" }
    end

    # Every entry of the type as the shop has it now: [{ "id", "handle", "name" }].
    # A list that does not end is no reading: half a list would create a
    # second entry.
    def read_entries(type)
      found = []
      cursor = nil
      PAGE_LIMIT.times do
        connection = @client.query(Shopify::Mutations::ENTRIES, { "type" => type, "first" => PAGE, "after" => cursor }).data["metaobjects"].to_h
        page = connection["pageInfo"] or raise Incomplete, "The shop's list of #{type} entries came without its end."
        found.concat(Array(connection["nodes"]).map { |node| { "id" => node["id"].to_s, "handle" => node["handle"], "name" => node["displayName"].presence || node["handle"].to_s } })
        unless page["hasNextPage"]
          step("entries", "ok", operation: "PushEntries", variables: { "type" => type }, about: { "read" => found.size })
          return found
        end

        cursor = page["endCursor"]
      end
      raise Incomplete, "The shop's list of #{type} entries did not end after #{PAGE_LIMIT} pages."
    end

    def names_of(franchise) = ([ franchise.name, franchise.official_name ] + franchise.aliases.map(&:name)).compact.uniq

    # --- what the reading found ---------------------------------------------------

    def several(franchise, same)
      result(
        "blocked",
        "The shop has #{same.size} entries of the name or a spelling of \"#{franchise.name}\" (#{listed(same)}): which one is meant is not guessed. " \
        "Remove one in Shopify, then read the shop's entries again. #{NOTHING_SENT}"
      )
    end

    def not_shown(franchise, unseen, similar)
      result(
        "similar",
        "The shop has #{unseen.one? ? 'a similar entry' : 'similar entries'} the page had not shown: #{listed(unseen)}. If \"#{franchise.name}\" is one of them, say so " \
        "(\"is the same as …\"); if not, the button now names them and creates the entry. #{NOTHING_SENT}",
        similar: similar.map { |entry| entry.slice("id", "name") }
      )
    end

    def listed(entries) = entries.map { |entry| "\"#{entry['name']}\"" }.join(", ")

    # The shop's entry is the franchise's: what a reading of the references
    # would have done (Franchises::ShopSync), without another request.
    def link(franchise, entry, type)
      other = Franchise.where(shopify_metaobject_id: entry["id"]).where.not(id: franchise.id).first
      if other
        return result("blocked", "The shop's entry \"#{entry['name']}\" is the entry of \"#{other.name}\" in the directory: say that \"#{franchise.name}\" is the same as it. #{NOTHING_SENT}")
      end
      return result("blocked", "The shop named an entry \"#{entry['name']}\" without an ID the app knows. #{NOTHING_SENT}") unless entry["id"].match?(ID)

      take(franchise, entry, type)
      step("link", "ok", about: { "entry" => entry["id"] })
      result("linked", "The shop had the entry \"#{entry['name']}\" already: it is linked, and nothing was created.", id: entry["id"])
    end

    # --- the one write ---------------------------------------------------------------

    def create(franchise, type, definition, similar)
      variables = { "metaobject" => Shopify::Mutations.entry_input(type, franchise.name, definition) }
      payload = send_once(variables) or return @outcome
      errors = Array(payload["userErrors"]).map { |error| error.slice("field", "message", "code").compact }
      step("create_entry", errors.empty? ? "ok" : "refused", operation: "CreateEntry", variables: variables, errors: errors)
      return result("refused", "The shop refused the entry: #{errors.filter_map { |error| error['message'] }.join(' | ').truncate(300)}. Nothing was created.") if errors.any?

      node = payload["metaobject"].to_h
      unless node["id"].to_s.match?(ID)
        return result("unknown", "The shop accepted the entry and named no ID. #{LOOK}")
      end

      entry = { "id" => node["id"], "handle" => node["handle"], "name" => node["displayName"].presence || franchise.name }
      take(franchise, entry, type)
      read_back(franchise, entry, type, similar)
    end

    # The creation, sent once. Returns the mutation's payload, or nil with
    # @outcome set where the request raised: whatever was raised, nothing
    # is sent again.
    def send_once(variables)
      @sent = true
      @client.query(Shopify::Mutations::CREATE_ENTRY, variables).data["metaobjectCreate"].to_h
    rescue *NOT_CARRIED_OUT => e
      step("create_entry", "failed", operation: "CreateEntry", variables: variables, errors: [ { "message" => clean(e) } ])
      @outcome = result("failed", "The shop did not carry the creation out: #{clean(e)} Nothing was created.")
      nil
    rescue Shopify::Error => e
      step("create_entry", "unknown", operation: "CreateEntry", variables: variables, errors: [ { "message" => clean(e) } ])
      @outcome = result("unknown", "The request to create the entry failed (#{clean(e)}), and whether the shop created it is not known here. Nothing is sent again by itself. #{LOOK}")
      nil
    end

    # The link and the stored references' row, at once and before anything
    # else is asked: from here on the franchise has its entry, whatever a
    # later request does.
    def take(franchise, entry, type)
      Franchise.transaction do
        franchise.update!(shopify_metaobject_id: entry["id"])
        @directory.add_alias(franchise, entry["name"])
        unless ShopReference.exists?(shop_id: entry["id"])
          Shopify::References.add_entry(type: type, shop_id: entry["id"], handle: entry["handle"], name: entry["name"], now: @now.call)
        end
      end
      EventLog.info("franchise.entry_linked", franchise: franchise.id, entry: entry["id"])
    end

    def read_back(franchise, entry, type, similar)
      shown = @client.query(Shopify::Mutations::ENTRY, { "id" => entry["id"] }).data["metaobject"].to_h
      as_planned = shown["id"] == entry["id"] && shown["type"] == type && Similarity.same?(shown["displayName"], franchise.name)
      step("read_back", as_planned ? "ok" : "failed", operation: "PushEntry", variables: { "id" => entry["id"] }, about: shown.slice("type", "displayName", "handle"))
      similar = similar.map { |found| found.slice("id", "name") }
      return result("created", "The entry \"#{shown['displayName']}\" was created and read back.", id: entry["id"], similar: similar) if as_planned

      result(
        "unknown",
        "The shop accepted the entry (#{entry['id']}) and does not show it as a #{type} entry named \"#{franchise.name}\"" \
        "#{" (it shows \"#{shown['displayName']}\")" if shown['displayName'].present?}: look at it in Shopify (Content, Metaobjects). The franchise is linked to it.",
        id: entry["id"], similar: similar
      )
    rescue Shopify::Error => e
      step("read_back", "failed", operation: "PushEntry", variables: { "id" => entry["id"] }, errors: [ { "message" => clean(e) } ])
      result("unknown", "The shop accepted the entry (#{entry['id']}), and reading it back failed (#{clean(e)}): look at it in Shopify (Content, Metaobjects). The franchise is linked to it.", id: entry["id"])
    end

    # --- the record ------------------------------------------------------------------

    def step(name, status, operation: nil, variables: nil, errors: [], about: nil)
      @steps << { "name" => name, "status" => status, "operation" => operation, "variables" => variables, "errors" => errors.presence, "about" => about.presence }.compact
    end

    def result(status, detail, id: nil, similar: []) = self.class.result(status, detail, id: id, similar: similar, steps: @steps)

    # A message of the client, which names no credential (it is cleaned
    # before it is raised), as one sentence.
    def clean(error) = "#{error.message.squish.delete_suffix('.').truncate(300)} (#{error.class.name.demodulize})."
  end
end
