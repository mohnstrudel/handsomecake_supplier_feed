module Admin
  # What the head of a product's page shows on every tab (#77, PR 4;
  # docs/design/README.md, "The product page"): the name and what kind of
  # name it is, the franchise and the studio, the scales and the edition size
  # (#111), the import key, the steps, the images by status and what the model
  # work cost. From the database alone:
  # it builds no client, writes nothing and decides nothing. The words are
  # Admin::ProductHelper's.
  class ProductHead
    # The prepared product was not handed in: it is looked up as the
    # synchronisation's listing links it (Imports::Intake.linked).
    UNSET = Object.new.freeze

    # The name in the title: the character where the prepared product names
    # one, else the title the shop gets, else the supplier's title.
    Name = Data.define(:text, :kind)
    # The prepared images by what counts (PreparedImage#status): approved,
    # waiting for a person, excluded, and all of them.
    ImageCounts = Data.define(:approved, :to_decide, :excluded, :total)
    # The model work of the listing as the tab "History" shows it: paid calls
    # (AiRequest::PAID), answers from the cache, the estimated cost of the
    # paid calls (a BigDecimal) and their tokens.
    Usage = Data.define(:calls, :cached, :cost, :input, :output)

    # The sums of #usage in one query, by FILTER: the paid calls are those
    # AiRequest.paid counts, an answer from the cache is none of them.
    PAID = "status IN (#{AiRequest::PAID.map { |status| "'#{status}'" }.join(', ')})".freeze
    USAGE = [
      "COUNT(*) FILTER (WHERE #{PAID})",
      "COUNT(*) FILTER (WHERE status = 'cached')",
      "COALESCE(SUM(estimated_cost) FILTER (WHERE #{PAID}), 0)",
      "COALESCE(SUM(input_tokens) FILTER (WHERE #{PAID}), 0)",
      "COALESCE(SUM(output_tokens) FILTER (WHERE #{PAID}), 0)"
    ].map { |sql| Arel.sql(sql) }.freeze

    attr_reader :product

    # steps: and images: are what the tab "Prepared data" has loaded already.
    def initialize(product, prepared: UNSET, steps: nil, images: nil)
      @product = product
      @prepared = prepared
      @steps = steps
      @images = images
    end

    def prepared
      @prepared = Imports::Intake.linked(product) if @prepared.equal?(UNSET)
      @prepared
    end

    def prepared? = !prepared.nil?

    def name
      @name ||= if prepared&.character.present? then Name.new(text: prepared.character, kind: :character)
      elsif prepared&.title.present? then Name.new(text: prepared.title, kind: :shop_title)
      else Name.new(text: product.title, kind: :supplier_title)
      end
    end

    # The franchise and the studio: the prepared product's, else the
    # supplier's words for them.
    def franchise = (prepared ? prepared.franchise&.name : product.franchise).presence
    def studio = (prepared ? prepared.studio : product.studio).presence

    # The scales of the variants the shop is offered, each once, in their
    # order; of a listing nobody prepared the scale the supplier states.
    def scales
      @scales ||= (prepared ? prepared.active_variants.map(&:scale) : [ product.scale ]).compact_blank.uniq
    end

    # How many pieces the edition has: the prepared product's number, else
    # the supplier's; nil where neither is stated.
    def edition_size = prepared ? prepared.edition_size : product.edition_size

    def key = prepared&.import_key

    def steps = @steps ||= (prepared ? prepared.steps.to_a : [])

    def image_counts
      @image_counts ||= begin
        statuses = if @images then @images.map(&:status).tally
        elsif prepared then PreparedImage.where(prepared_product_id: prepared.id).group(:status).count
        else {}
        end
        ImageCounts.new(approved: statuses["approved"].to_i, to_decide: statuses["manual_review"].to_i, excluded: statuses["excluded"].to_i,
                        total: statuses.values.sum)
      end
    end

    def usage
      @usage ||= begin
        calls, cached, cost, input, output = AiRequest.where(product_id: product.id).pick(*USAGE)
        Usage.new(calls: calls.to_i, cached: cached.to_i, cost: BigDecimal(cost.to_s), input: input.to_i, output: output.to_i)
      end
    end
  end
end
