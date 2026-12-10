module Seal
  # The subscription rules of the shop as Seal reports them, read without
  # assuming more about the answer than is needed: a rule is an object with
  # an "id" and a "name", and its products are a list "product_variants" of
  # { "product_id", "variant_id" }, Shopify's numbers as text, the variant
  # null for a whole product (seen on 2026-12-08).
  #
  # Seal's list is not the shop's: the group in Shopify has products the
  # rule does not list (docs/SHOPIFY.md). Whether a product has the plan is
  # asked of Shopify; this list only says whether Seal was told already.
  class Rules
    Rule = Data.define(:id, :name, :product_ids, :raw) do
      def includes?(product_id) = product_ids.include?(product_id.to_s[/\d+\z/])
    end

    def initialize(client: Client.new)
      @client = client
    end

    # Every rule, all pages. A page that brings nothing new ends the list.
    def all
      found = {}
      (1..Client::PAGE_LIMIT).each do |page|
        fresh = self.class.extract(@client.rules_page(page)).reject { |rule| found.key?(rule.id) }
        break if fresh.empty?

        fresh.each { |rule| found[rule.id] = rule }
      end
      found.values
    end

    # The rule with this name, with its products. nil when there is none or
    # more than one: a product is not added to a rule that was guessed.
    def named(name)
      key = Imports::Names.title_key(name)
      matches = all.select { |rule| Imports::Names.title_key(rule.name) == key }
      return nil unless matches.one?

      self.class.extract(@client.rule(matches.first.id)).detect { |rule| rule.id == matches.first.id } || matches.first
    end

    # The rules anywhere in an answer.
    def self.extract(node)
      case node
      when Array then node.flat_map { |item| extract(item) }
      when Hash
        return [ build(node) ] if node["id"].present? && node["name"].is_a?(String) && (node.key?("product_variants") || node.key?("selling_plans"))

        node.values.flat_map { |value| extract(value) }
      else []
      end
    end

    def self.build(node)
      products = Array(node["product_variants"]).grep(Hash).filter_map { |entry| entry["product_id"].to_s[/\d+\z/] }.uniq
      Rule.new(id: node["id"].to_s, name: node["name"].to_s.squish, product_ids: products, raw: node)
    end
  end
end
