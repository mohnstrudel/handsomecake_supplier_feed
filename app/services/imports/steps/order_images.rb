module Imports
  module Steps
    # The first two images of a new product in the shop (owner, 2026-12-15,
    # #80; docs/IMPORT.md, "The image order"). A model describes how each
    # approved photo frames the statue (Ai::Tasks::DescribeFraming); the
    # rule chooses the first and the second (Imports::ImageOrder). The two
    # places are prepared fields (first_image_sha256, second_image_sha256):
    # a place a person set is locked, kept, and chosen around.
    #
    # Nothing is chosen or asked for a product the shop has: its images
    # keep the order they have there. Where nothing fits, the model was not
    # sure or no answer came, the supplier's order stays: a note, never a
    # reason for a review (owner, 2026-12-16).
    class OrderImages < Base
      step "image_order"
      requires "image_review", "analysis"

      # The record a migration wrote for every product prepared before the
      # step existed (owner, 2026-12-16: the backlog keeps the supplier's
      # order). It is no digest; it holds until a person's decision resets
      # it or a person runs the step.
      BEFORE = "before-image-order".freeze
      PLACES = %w[first_image_sha256 second_image_sha256].freeze
      # Why the supplier's order stays where the model gave no answer.
      KEPT = {
        "refused" => "The model refused to describe the photos: the supplier's order stays.",
        "unusable" => "The model's description of the photos was cut off or garbled: the supplier's order stays.",
        "unavailable" => "A photo is gone at the supplier or changed since its review: the supplier's order stays."
      }.freeze

      # The photos shown, the places a person set, whether the shop has the
      # product, the rule. Not the places the step writes itself.
      def input
        {
          "images" => shown.map(&:sha256),
          "placed" => PLACES.select { |name| prepared.locked?(name) }.index_with { |name| prepared.public_send(name) },
          "in_shop" => in_shop?,
          "rule" => ImageOrder::VERSION
        }
      end

      def alternate_fingerprints = [ BEFORE ]

      def call
        return outcome(details: { "ordered" => false, "in_shop" => true }) if in_shop?
        return outcome(details: { "ordered" => false, "set_by_person" => true }) if PLACES.all? { |name| prepared.locked?(name) }

        photos = shown
        if photos.size < 2
          place(nil, nil)
          return outcome(details: { "ordered" => false, "photos" => photos.size })
        end

        context.require_model!
        described = Ai::Tasks::DescribeFraming.new(client: context.client, workspace: context.workspace).call(product, verdicts: photos.map(&:verdict))
        unless described.answered?
          place(nil, nil)
          return outcome(details: { "ordered" => false, "photos" => photos.size, "answer" => described.result }, notes: [ kept(KEPT.fetch(described.result)) ])
        end

        rule_photos = photos.map { |image| ImageOrder::Photo.new(sha256: image.sha256, visual_hash: image.visual_hash, facts: described.facts[image.sha256]) }
        choice = ImageOrder.choose(rule_photos, first: placed("first_image_sha256"), second: placed("second_image_sha256"))
        place(choice.first, choice.second)
        report(choice, photos, described)
      end

      private

      def in_shop? = prepared.shop_product.present?
      def shown = Ai::Tasks::DescribeFraming.shown(prepared.images.to_a)
      def placed(name) = (prepared.public_send(name) if prepared.locked?(name))

      # A place a person set is left alone (PreparedFields#prepare).
      def place(first, second)
        prepared.prepare("model", "first_image_sha256" => first, "second_image_sha256" => second)
        prepared.save!
      end

      def kept(detail) = reason("image_order_kept", detail)

      def report(choice, photos, described)
        details = {
          "ordered" => choice.why_first.present? || choice.why_second.present?,
          "photos" => photos.size, "first" => number(photos, choice.first), "second" => number(photos, choice.second),
          "shots" => photos.to_h { |image| [ image.sha256, line(described.facts[image.sha256], photos) ] }
        }.compact

        if choice.first.nil?
          return outcome(details: details, notes: [ kept("No photo shows the whole statue, or most of it centred, for sure: the supplier's order stays.") ])
        end

        # Worth a note only where the shop's first two differ from the supplier's.
        return outcome(details: details) unless moved?(choice)

        first = "First in the shop: #{number(photos, choice.first)} (#{choice.why_first || 'set by a person'})."
        second = choice.second ? "On hover: #{number(photos, choice.second)} (#{choice.why_second || 'set by a person'})." : "On hover: no photo fits; the next one in the supplier's order."
        outcome(details: details, notes: [ reason("image_order_chosen", "#{first} #{second}") ])
      end

      def moved?(choice)
        gallery = prepared.images.to_a
        ImageOrder.arrange(gallery, first: choice.first, second: choice.second).first(2) != ImageOrder.arrange(gallery, first: nil, second: nil).first(2)
      end

      # The supplier's number of the photo with this file, as the page shows it.
      def number(photos, sha256)
        image = sha256 && photos.find { |photo| photo.sha256 == sha256 }
        "##{image.position + 1}" if image
      end

      # What the model said about a photo, in a few words, for the page.
      def line(facts, photos)
        return "not described" if facts.nil?

        words =
          if !facts.statue? then [ facts.kind ]
          elsif facts.framing == "detail" then [ "close-up: #{facts.detail.tr('_', ' ').sub('face upper body', 'face or upper body')}", facts.view ]
          else [ facts.framing, facts.position, facts.fill, facts.view ]
          end
        words << "closer view of #{number(photos, facts.closer_view_of)}" if facts.closer_view_of
        text = (words - [ "none" ]).join(", ")
        facts.confidence == "high" ? text : "#{text} (#{facts.confidence})"
      end
    end
  end
end
