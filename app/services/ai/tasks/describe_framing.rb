module Ai
  module Tasks
    # The image framing (owner, 2026-12-15, #80; docs/AI.md, "The image
    # framing"): what kind of picture each approved photo of a product is,
    # and how it frames the statue (Prompts::ImageFraming). The model
    # describes; which photo is first and which second in the shop is
    # decided by code (Imports::ImageOrder).
    #
    # The photos are shown through Ai::Photos.sheets: approved only, each
    # file once, the first MAX_IMAGES in gallery order, each checked against
    # the file the content review approved. Their files are fetched only if
    # the question was not answered before.
    #
    # What code checks in the answer:
    # 1. a number that was not shown, or a second entry for a number, is
    #    dropped; a photo without an entry has no facts;
    # 2. an entry with a value the schema does not name is dropped;
    # 3. an entry that contradicts itself is dropped: a statue framed
    #    "none", the whole statue with a close-up's subject, a close-up
    #    without one;
    # 4. closer_view_of counts only where it names another photo that was
    #    shown and is itself the whole statue or most of it; otherwise it
    #    is null.
    # A kind other than "statue" is kept, and is never a candidate
    # (Imports::ImageOrder).
    class DescribeFraming
      MAX_IMAGES = Prompts::ImageFraming::MAX_IMAGES
      FIELDS = {
        "kind" => Prompts::ImageFraming::KINDS, "framing" => Prompts::ImageFraming::FRAMINGS, "position" => Prompts::ImageFraming::POSITIONS,
        "fill" => Prompts::ImageFraming::FILLS, "detail" => Prompts::ImageFraming::DETAILS, "view" => Prompts::ImageFraming::VIEWS,
        "confidence" => Prompts::ImageFraming::CONFIDENCES
      }.freeze
      OVERVIEWS = %w[whole most].freeze

      # result: "answered", "refused", "unusable" (cut off or garbled) or
      # "unavailable" (a photo is gone or cannot be read). facts:
      # { SHA-256 => Imports::ImageOrder::Facts } for the photos the answer
      # described usably. photos: how many were shown.
      Result = Data.define(:result, :facts, :detail, :photos, :cached, :model) do
        def answered? = result == "answered"
      end

      # The photos the question shows, of anything that says whether it is
      # approved and names its file (PreparedImage, ReviewGallery::Verdict):
      # approved only, each file once, the first MAX_IMAGES in gallery order.
      def self.shown(images) = images.select(&:approved?).uniq(&:sha256).first(MAX_IMAGES)

      def initialize(client:, workspace:, model: FeedSettings.ai_vision_model)
        @client = client
        @workspace = workspace
        @model = model
      end

      # verdicts: Ai::Tasks::ReviewGallery::Verdict, in gallery order
      # (PreparedImage#verdict).
      def call(product, verdicts:)
        sheets = Photos.sheets(self.class.shown(verdicts), workspace: @workspace, max: MAX_IMAGES)
        numbered = sheets.flat_map { |sheet| sheet.numbers.zip(sheet.verdicts) }.to_h
        result = @client.call(Prompts::ImageFraming.request(sheets, model: @model), product: product)
        if result.refused?
          outcome("refused", {}, result.refusal, numbered.size, result.cached?)
        else
          outcome("answered", facts(numbered, result.output), nil, numbered.size, result.cached?)
        end
      rescue UnusableAnswerError => e
        outcome("unusable", {}, e.message, (numbered || {}).size, false)
      rescue Images::ChangedError
        # Another file than the review approved is no missing photo: its
        # content review is due again (Imports::Pipeline; #120).
        raise
      rescue Http::NotFoundError, Images::Error => e
        # A refusal by the image host (Http::BlockedError, RobotsDisallowedError)
        # is not caught: it ends the run (AGENTS.md, rule 7).
        outcome("unavailable", {}, e.message, (numbered || {}).size, false)
      end

      private

      def outcome(result, facts, detail, photos, cached)
        Result.new(result: result, facts: facts, detail: detail.to_s.truncate(200).presence, photos: photos, cached: cached, model: @model)
      end

      # { SHA-256 => Facts }
      def facts(numbered, output)
        entries = {}
        Array(output["photos"]).grep(Hash).each do |entry|
          number = entry["number"]
          next unless number.is_a?(Integer) && numbered.key?(number) && !entries.key?(number)

          entries[number] = entry
        end
        entries.select! { |_number, entry| usable?(entry) }

        entries.to_h do |number, entry|
          target = entry["closer_view_of"]
          closer = target if target.is_a?(Integer) && target != number && OVERVIEWS.include?(entries.dig(target, "framing")) && entries.dig(target, "kind") == "statue"
          facts = Imports::ImageOrder::Facts.new(
            **FIELDS.keys.to_h { |field| [ field.to_sym, entry[field] ] }, closer_view_of: closer && numbered.fetch(closer).sha256
          )
          [ numbered.fetch(number).sha256, facts ]
        end
      end

      def usable?(entry)
        return false unless FIELDS.all? { |field, values| values.include?(entry[field]) }
        return true unless entry["kind"] == "statue"

        case entry["framing"]
        when "none" then false
        when "detail" then entry["detail"] != "none"
        when "whole" then entry["detail"] == "none"
        else true
        end
      end
    end
  end
end
