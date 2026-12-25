module Franchises
  # Gives a franchise a person confirmed its entry in the shop, or links the
  # entry the shop has (#115; owner, 2026-12-23: "nach dem Confirm soll ein
  # Push an Shopify erfolgen"; docs/SHOPIFY.md, "A franchise's entry").
  #
  #   result = entry.call(franchise, name: name, shown: ids)   # entry: built with the job's client
  #   result.status   # created, linked, similar, blocked, refused, failed, unknown
  #
  # FranchisePushJob calls it and nothing else does, with the client it
  # built for one confirmed request. Under the lock of all such creations,
  # in this order:
  #
  # 1. The franchise as it stands now (confirmed, without an entry, called
  #    what the button named); the type of the shop's franchise entries,
  #    from the stored references; the scopes the shop granted; the type's
  #    definition. A type that requires more than a name gets nothing sent.
  # 2. Every entry of the type, read anew to the last page. A reading that
  #    fails or does not end creates nothing.
  # 3. An entry of the franchise's name, official name or a known spelling
  #    is linked, never created again; several of them stop. A similar
  #    entry the page had not shown stops as well (Franchises::Similarity).
  # 4. The franchise read from the database once more: reading the shop
  #    took time, and a franchise that was renamed, merged or given an
  #    entry in that time gets nothing sent. (The page refuses a rename and
  #    a merge during an attempt; this is the check that does not rest on
  #    the page.) Then metaobjectCreate, once, with the name alone. No
  #    other mutation.
  # 5. At once the link (franchises.shopify_metaobject_id) and the row of
  #    the stored references, so that the next plan finds the entry.
  # 6. The entry read back by its ID: "created" only where the shop shows
  #    it with that name.
  #
  # Nothing is sent a second time, here or by the job: a creation whose
  # outcome is not known ends as "unknown", and the next attempt, which a
  # person asks for, begins again with the reading of step 2.
  #
  # A result's sentence says what happened, in words for a person who does
  # not know the code (#118). What to do next is the page's to say, from
  # what holds when it is read: a stored sentence must not name a button
  # that is gone by then.
  class ShopEntry
    # similar: the similar entries this run's reading found ([{ "id", "name", "handle" }]).
    Result = Data.define(:status, :detail, :shopify_metaobject_id, :similar, :steps)

    PAGE = 250
    PAGE_LIMIT = 40
    ID = %r{\Agid://shopify/Metaobject/\d+\z}
    NOTHING_SENT = "Nothing was sent.".freeze
    BUSY = "Another franchise's entry was still being created after #{Lock::WAIT.to_i} seconds. #{NOTHING_SENT}".freeze
    NO_TYPE = "The app does not know yet where the shop keeps its franchises. Open a product's page and press \"Read the shop's entries again\", then try again. #{NOTHING_SENT}".freeze
    NO_PERMISSION = "The app may not create entries in the shop yet: the shop has to grant it the permission %s (approve the app's new version in Shopify). #{NOTHING_SENT}".freeze
    BY_HAND = "Create \"%s\" in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\". #{NOTHING_SENT}".freeze
    READ_AGAIN = "then open a product's page and press \"Read the shop's entries again\"".freeze
    LOOK = "Look in Shopify (Content, Metaobjects) whether the entry is there.".freeze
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

    # name: what the franchise was called on the button the person pressed.
    # shown: the IDs of the shop's similar entries the page named beside it.
    def call(franchise, name: franchise.name, shown: [])
      Lock.with_entries do |acquired|
        next result("blocked", BUSY) unless acquired

        run(franchise.id, name.to_s, Array(shown).map(&:to_s))
      end
    end

    private

    def run(id, name, shown)
      franchise, changed = as_it_stands(id, name)
      return result("blocked", changed) if changed

      type = Shopify::References.latest.franchise_type or return result("blocked", NO_TYPE)
      missing = missing_scopes
      return result("blocked", format(NO_PERMISSION, missing.join(", "))) if missing.any?

      definition = definition_of(type)
      more = more_than_a_name(definition)
      return result("blocked", "#{more} #{format(BY_HAND, franchise.name)}") if more

      entries = read_entries(type)
      same = entries.select { |entry| names_of(franchise).any? { |spelling| Similarity.same?(spelling, entry["name"]) } }
      return several(franchise, same) if same.many?
      return link(franchise, same.first, type) if same.one?

      similar = entries.select { |entry| [ franchise.name, franchise.official_name ].compact.any? { |spelling| Similarity.similar?(spelling, entry["name"]) } }
      unseen = similar.reject { |entry| shown.include?(entry["id"]) }
      return not_shown(unseen, similar) if unseen.any?

      create(franchise, type, definition, similar)
    rescue Incomplete => e
      result("failed", "#{e.message} #{NOTHING_SENT}")
    rescue Shopify::Error => e
      raise if @sent

      result("failed", "Reading the shop failed: #{clean(e)} #{NOTHING_SENT}")
    end

    # The franchise as the database has it now, with its spellings, and a
    # sentence where it is no longer what the person confirmed: gone (a
    # merge removes the row), not confirmed, with an entry, or called
    # something else than the button named.
    def as_it_stands(id, name)
      franchise = Franchise.includes(:aliases).find_by(id: id)
      changed =
        if franchise.nil? then "\"#{name}\" is no longer in the list of franchises: it was merged into another one. #{NOTHING_SENT}"
        elsif !franchise.confirmed? then "\"#{franchise.name}\" is not confirmed. #{NOTHING_SENT}"
        elsif franchise.shopify_metaobject_id.present? then "\"#{franchise.name}\" has its entry in the shop already. #{NOTHING_SENT}"
        elsif franchise.name != name then "The button named \"#{name}\", and the franchise is called \"#{franchise.name}\" now. #{NOTHING_SENT}"
        end
      [ franchise, changed ]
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

    # Why the name alone does not make an entry, as a sentence; nil where
    # a name is enough.
    def more_than_a_name(definition)
      return "The app could not find out how the shop names a franchise: the shop has no such list, or the list has no field for the name." if definition["displayNameKey"].blank?

      (required(definition) - [ definition["displayNameKey"] ]).presence&.then do |keys|
        "The shop wants more than a name for a new franchise (it requires: #{keys.join(', ')}), and the app fills in the name only."
      end
    end

    # Every entry of the type as the shop has it now: [{ "id", "handle", "name" }].
    # A list that does not end is no reading: half a list would create a
    # second entry.
    def read_entries(type)
      found = []
      cursor = nil
      PAGE_LIMIT.times do
        connection = @client.query(Shopify::Mutations::ENTRIES, { "type" => type, "first" => PAGE, "after" => cursor }).data["metaobjects"].to_h
        page = connection["pageInfo"] or raise Incomplete, "The shop's list of franchises came without its end."
        found.concat(Array(connection["nodes"]).map { |node| { "id" => node["id"].to_s, "handle" => node["handle"], "name" => node["displayName"].presence || node["handle"].to_s } })
        unless page["hasNextPage"]
          step("entries", "ok", operation: "PushEntries", variables: { "type" => type }, about: { "read" => found.size })
          return found
        end

        cursor = page["endCursor"]
      end
      raise Incomplete, "The shop's list of franchises did not end after #{PAGE_LIMIT} pages."
    end

    def names_of(franchise) = ([ franchise.name, franchise.official_name ] + franchise.aliases.map(&:name)).compact.uniq

    # --- what the reading found ---------------------------------------------------

    def several(franchise, same)
      result(
        "blocked",
        "The shop has #{same.size} entries that could be \"#{franchise.name}\" (#{listed(same)}), and the app does not guess which one is meant. " \
        "Remove one of them in Shopify, #{READ_AGAIN}. #{NOTHING_SENT}"
      )
    end

    def not_shown(unseen, similar)
      result(
        "similar",
        "The shop has #{unseen.one? ? 'an entry' : 'entries'} with a similar name that the page had not shown yet: #{listed(unseen)}. #{NOTHING_SENT}",
        similar: named(similar)
      )
    end

    def listed(entries) = entries.map { |entry| "\"#{entry['name']}\"" }.join(", ")
    def named(entries) = entries.map { |entry| entry.slice("id", "name", "handle") }

    # The shop's entry is the franchise's: what a reading of the references
    # would have done (Franchises::ShopSync), without another request.
    def link(franchise, entry, type)
      other = Franchise.where(shopify_metaobject_id: entry["id"]).where.not(id: franchise.id).first
      if other
        return result(
          "blocked",
          "The shop's entry \"#{entry['name']}\" already belongs to \"#{other.name}\" in this list. If \"#{franchise.name}\" is the same franchise, " \
          "choose \"#{other.name}\" under \"is the same as …\" in the row of \"#{franchise.name}\". #{NOTHING_SENT}"
        )
      end
      return result("blocked", "The shop named the entry \"#{entry['name']}\" in a way the app does not understand. #{NOTHING_SENT}") unless entry["id"].match?(ID)

      _, changed = as_it_stands(franchise.id, franchise.name)
      return result("blocked", changed) if changed

      take(franchise, entry, type, created: false)
      step("link", "ok", about: { "entry" => entry["id"] })
      result("linked", "The shop already had the entry \"#{entry['name']}\": it is linked now, and nothing was created.", id: entry["id"])
    end

    # --- the one write ---------------------------------------------------------------

    def create(franchise, type, definition, similar)
      # Read once more, right before the one request that cannot be taken
      # back: the name that is sent is the name the franchise has now.
      _, changed = as_it_stands(franchise.id, franchise.name)
      return result("blocked", changed) if changed

      variables = { "metaobject" => Shopify::Mutations.entry_input(type, franchise.name, definition) }
      payload = send_once(variables) or return @outcome
      errors = Array(payload["userErrors"]).map { |error| error.slice("field", "message", "code").compact }
      step("create_entry", errors.empty? ? "ok" : "refused", operation: "CreateEntry", variables: variables, errors: errors)
      return result("refused", "The shop refused the entry: #{errors.filter_map { |error| error['message'] }.join(' | ').truncate(300)}. Nothing was created.") if errors.any?

      node = payload["metaobject"].to_h
      unless node["id"].to_s.match?(ID)
        return result("unknown", "The shop accepted the request and did not say which entry it created. #{LOOK}")
      end

      entry = { "id" => node["id"], "handle" => node["handle"], "name" => node["displayName"].presence || franchise.name }
      take(franchise, entry, type, created: true)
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
      @outcome = result("failed", "The shop did not carry the request out: #{clean(e)} Nothing was created.")
      nil
    rescue Shopify::Error => e
      step("create_entry", "unknown", operation: "CreateEntry", variables: variables, errors: [ { "message" => clean(e) } ])
      @outcome = result("unknown", "The request to create the entry failed (#{clean(e)}), so the app does not know whether the shop created it. Nothing is sent again by itself. #{LOOK}")
      nil
    end

    # The link and the stored references' row, at once and before anything
    # else is asked: from here on the franchise has its entry, whatever a
    # later request does.
    def take(franchise, entry, type, created:)
      @directory.link_entry(franchise, id: entry["id"], name: entry["name"], handle: entry["handle"], type: type, created: created, now: @now.call)
      EventLog.info("franchise.entry_linked", franchise: franchise.id, entry: entry["id"])
    end

    def read_back(franchise, entry, type, similar)
      shown = @client.query(Shopify::Mutations::ENTRY, { "id" => entry["id"] }).data["metaobject"].to_h
      as_planned = shown["id"] == entry["id"] && shown["type"] == type && Similarity.same?(shown["displayName"], franchise.name)
      step("read_back", as_planned ? "ok" : "failed", operation: "PushEntry", variables: { "id" => entry["id"] }, about: shown.slice("type", "displayName", "handle"))
      return result("created", "The entry \"#{shown['displayName']}\" was created, and the shop shows it.", id: entry["id"], similar: named(similar)) if as_planned

      result(
        "unknown",
        "The shop accepted the entry and does not show it as a franchise named \"#{franchise.name}\"" \
        "#{" (it shows \"#{shown['displayName']}\")" if shown['displayName'].present?}. The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).",
        id: entry["id"], similar: named(similar)
      )
    rescue Shopify::Error => e
      step("read_back", "failed", operation: "PushEntry", variables: { "id" => entry["id"] }, errors: [ { "message" => clean(e) } ])
      result("unknown", "The shop accepted the entry, and reading it back failed (#{clean(e)}). The franchise is linked to it: look at the entry in Shopify (Content, Metaobjects).", id: entry["id"])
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
