module Shopify
  # Where the shop says the goods of a product are (the metafield
  # warehouse_location), and the one step a maintenance run makes of it by
  # the supplier's listing (owner, 2026-12-29, #168: "IN STOCK at FNC should
  # at once become 'Released in China' with us"; docs/SHOPIFY.md, "Released
  # in China"): from the entry in-production to the entry warehouse-china,
  # and never from or to another. The entries are the shop's own, from the
  # latest reading of its references; where it lacks one of them, nothing is
  # written.
  #
  #   entries = Shopify::WarehousePlace.entries(references)       # => Entries or nil
  #   Shopify::WarehousePlace.moves?(link, had: value, entries: entries, arrival: arrival)
  #   Shopify::WarehousePlace.read(ids, client: client)            # => { product ID => value or nil }
  module WarehousePlace
    KEY = "warehouse_location".freeze
    TYPE = "metaobject_reference".freeze
    # The step of a maintenance run.
    STEP = "warehouse_location".freeze
    # The note of a write the shop accepted and does not show.
    NOT_SHOWN = "warehouse_location_not_shown".freeze
    # What the step says about itself where the goods arrived.
    GOODS_ARRIVED = "goods_arrived".freeze
    # What can fail about the reading alone, while the shop answers other requests.
    FAILURES = [ *Catalogue::FAILURES, NotReadError ].freeze
    # The most products one request asks for.
    BATCH = 100
    QUERY = <<~GRAPHQL.freeze
      query WarehousePlaces($ids: [ID!]!) {
        nodes(ids: $ids) { ... on Product { id metafield(namespace: "#{References::NAMESPACE}", key: "#{KEY}") { value } } }
      }
    GRAPHQL

    # The two entries, as rows of the shop's references.
    Entries = Data.define(:from, :to)

    module_function

    def entries(references)
      definition = references.definition(KEY)&.data
      return unless definition && definition["type"] == TYPE

      from, to = [ Imports::WarehouseLocation::IN_PRODUCTION, Imports::WarehouseLocation::WAREHOUSE_CHINA ].map do |place|
        references.entry_by_handle(definition["points_to"], ProductPlan::WAREHOUSE_HANDLES.fetch(place))
      end
      Entries.new(from: from, to: to) if from && to
    end

    # Whether the step is to be made: had, the entry the shop's product has
    # now. A product the import created, or one whose stock a person took
    # over, whose goods arrived. A person who set another place on the
    # product's page, and so locked it there, is obeyed. kept: whether the
    # import keeps its stock, where the caller knows it.
    def moves?(link, had:, entries:, arrival:, kept: nil)
      return false if entries.nil? || arrival.nil? || had != entries.from.shop_id
      return false unless link.created? || (kept.nil? ? link.stock_kept? : kept)

      prepared = link.prepared_product
      !prepared.locked?(KEY) || prepared.warehouse_location == Imports::WarehouseLocation::WAREHOUSE_CHINA
    end

    # Why nothing of it is written by itself, whatever the goods do: a person
    # paused the product ("paused"), or a person or the import excluded it
    # ("excluded"); nil otherwise. A person's own run may write it.
    def held(prepared)
      if prepared.paused? then "paused"
      elsif prepared.ruled_out? || prepared.excluded? then "excluded"
      end
    end

    # What the shop's products have, by queries. A product the shop no longer
    # has is missing from the answer; an answer that leaves something out
    # without saying so is an error.
    def read(ids, client: Client.new)
      ids.uniq.each_slice(BATCH).each_with_object({}) do |batch, found|
        nodes = client.query(QUERY, { "ids" => batch }).data["nodes"]
        raise NotReadError, "The shop answered #{Array(nodes).size} products for #{batch.size}: their warehouse location was not read." unless nodes.is_a?(Array) && nodes.size == batch.size

        batch.zip(nodes).each do |id, node|
          next if node.nil?
          raise NotReadError, "The shop's answer for #{id} does not say its warehouse location: it was not read." unless node["id"] == id && node.key?("metafield")

          found[id] = node.dig("metafield", "value").presence
        end
      end
    end
  end
end
