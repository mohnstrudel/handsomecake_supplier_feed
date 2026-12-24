module Imports
  module Steps
    # The English description (Ai::Tasks::WriteCopy), written from the names
    # as they were prepared and from what the analysis saw, with the text in
    # use (DescriptionInstruction). The franchise is given with its full
    # title, so that the text keeps it where the title of the product uses a
    # short form. The material and the product's photos are given where the
    # text in use says so; the photos are those the analysis is shown,
    # approved images only (Ai::Photos). Of the supplier's description it
    # is given the lines code kept (ListingDescription, #100): no payment
    # plan, no shipping table. Where none was kept, the description is
    # written from the names, the title and what the photos show.
    class WriteDescription < Base
      step "copy"
      requires "identity"

      # How many of the money amounts found a person is shown.
      MONEY_SHOWN = 3

      # What the step reads: the description as code cuts it, so that a new
      # price in the payment plan writes nothing again; the material and the
      # photos each only while the text in use sends them. The text and the
      # model are not part of the input, so that saving them writes no
      # description again (docs/AI.md, "The description prompt").
      def input = shape(in_use.wording.material_in_data, in_use.wording.photos_in_data)

      # Whether the material and the photos are sent is part of the text, so
      # the input in each of these four shapes is the same input: a record
      # taken in any of them holds while the values are the same. Switching
      # either on or off makes no step due, and neither did the deploys that
      # added them; a change of the material, or of the approved photos,
      # makes the step due where the description was written with it.
      #
      # Each of the four stands here a second time as it was until #100, with
      # the stored description in place of its cut: a record taken then holds
      # while what it read is the same, so the deploy writes no description
      # again and asks no model (the owner said yes to #100 on 2026-12-24
      # knowing that descriptions that exist stay). Such a record still ends
      # with any change of the stored text.
      def alternate_fingerprints
        [ lines, stored ].product([ false, true ], [ false, true ]).map do |description, with_material, with_photos|
          Fingerprint.digest(shape(with_material, with_photos, description: description))
        end
      end

      def call
        return outcome(details: { "locked" => true }) if prepared.locked?("copy")
        # Without an analysis nobody has seen the product: nothing is written about it.
        return store(nil, details: { "written" => false }) if prepared.analysis.blank?

        context.require_model!
        result = Ai::Tasks::WriteCopy.new(client: context.client, workspace: context.workspace, wording: in_use.wording, model: in_use.model)
                                     .call(product, analysis: facts, description: lines, material: material, verdicts: prepared.images.map(&:verdict))
        # Which instructions were refused matters as much as which were answered.
        refused = { "written" => false, "instructions" => result.wording.version, **photos_shown(result) }
        return store(nil, details: refused, review: [ reason("copy_refused", result.refusal.to_s.truncate(200)) ]) if result.refused?

        # The length the instructions asked for, not one the model claims.
        words = result.wording.words
        review = result.within_length? ? [] : [ reason("copy_length", "The paragraph has #{result.word_count} words; #{words.min} to #{words.max} are wanted.") ]
        # A price has no place in a description, whatever the rules of the
        # wording say: the shop shows it elsewhere, and a description is not
        # written again when it changes.
        review << reason("copy_money_amount", money(result.money_amounts)) if result.money_amounts.any?
        store(result.copy, details: { "written" => true, "words" => result.word_count, "instructions" => result.wording.version, **photos_shown(result) }, review: review)
      end

      private

      # The text in use and its model, read once for the input and the call.
      def in_use = @in_use ||= DescriptionInstruction.in_use

      # The lines of the supplier's description code kept, as the model is
      # given them: a long one whole (ListingDescription#long_lines).
      def lines = @lines ||= ListingDescription.for(product).long_lines

      # The description as the step read it and sent it until #100. Frozen:
      # records hold by its digest, products of the shop included. Sent to
      # nobody.
      def stored = @stored ||= product.description.to_s.squish.truncate(Ai::Prompts::ProductAnalysis::DESCRIPTION_LIMIT)

      # What the step reads whatever the text in use, but for the description.
      def data
        @data ||= { "facts" => facts, "title" => product.original_title, "studio" => product.studio, "locked" => prepared.locked?("copy") }
      end

      # The input with the material and the photos, each where it is sent.
      def shape(with_material, with_photos, description: lines)
        input = data.merge("description" => description)
        input = input.merge("material" => material) if with_material
        input = input.merge("photos" => photos) if with_photos
        input
      end

      # The material the title names (Imports::Title).
      def material = prepared.material.presence || Material::DEFAULT

      # The photos the description is shown, named as the analysis names
      # its images: by the files the content review approved.
      def photos = @photos ||= Ai::Photos.chosen(prepared.images).map(&:sha256)

      # How many photos the model was shown, where it was shown any.
      def photos_shown(result) = result.photos.positive? ? { "photos" => result.photos } : {}

      # What a person is shown, in the order of the description. The same
      # text gives the same sentence, so that an acceptance holds for it.
      def money(found)
        shown = found.first(MONEY_SHOWN).map { |where, amount| "\"#{amount.truncate(30)}\" in #{where}" }
        more = found.size > MONEY_SHOWN ? " and #{found.size - MONEY_SHOWN} more" : ""
        "The description names #{found.size == 1 ? 'a money amount' : 'money amounts'}: #{shown.to_sentence}#{more}. " \
          "Correct the description where this is a price, or accept the finding."
      end

      def store(copy, **parts)
        prepared.prepare("model", copy: copy)
        prepared.save!
        outcome(**parts)
      end

      # The analysis with the names as they stand now, a person's correction included.
      def facts
        franchise = prepared.franchise
        named = franchise && (franchise.full_name == franchise.name ? franchise.name : "#{franchise.full_name} (#{franchise.name})")
        prepared.analysis.to_h.slice("visual_summary", "features").merge(
          "franchise" => named, "franchise_confidence" => "high",
          "characters" => prepared.character.present? ? [ { "name" => prepared.character, "confidence" => "high" } ] : []
        )
      end
    end
  end
end
