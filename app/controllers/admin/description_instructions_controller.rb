module Admin
  # The instructions the model gets for product descriptions (owner,
  # 2026-12-10; docs/AI.md, "The description prompt"). A person words them
  # inside a frame that stays in the code, and chooses the model that writes
  # the descriptions and their translations. Every save is a row of its own
  # (DescriptionInstruction), and a save does nothing else: no model is
  # asked, no run is queued and no description is written again. The text
  # in use is the one the next description is written with.
  class DescriptionInstructionsController < BaseController
    def show
      load_page
      @form = @wording_in_use
      @form_model = @in_use&.model
    end

    def create
      typed = typed_wording
      record = DescriptionInstruction.new(typed.merge("model" => typed_model, "action" => "saved", "saved_by" => current_admin.email))
      before = DescriptionInstruction.latest
      return unchanged("This is the text in use already: nothing was saved.") if record.valid? && same?(record, before)

      if record.save
        saved(record, "Saved. The next description is written with this text.#{model_sentence(record, before)} No model was asked and no description was written again.")
      else
        # The form again, as it was typed.
        switches = Ai::Prompts::ProductCopy::SWITCHES.index_with { |name| ActiveModel::Type::Boolean.new.cast(typed[name.to_s]) }
        @form = Ai::Prompts::ProductCopy::Wording.new(**typed.symbolize_keys, **switches)
        @form_model = record.model
        @errors = record.errors.full_messages
        load_page
        render :show, status: :unprocessable_content
      end
    end

    # Takes an earlier text again, with its model: a row of its own, with
    # the same wording and so the same version.
    def reuse
      earlier = DescriptionInstruction.find(params[:text_id])
      return redirect_to(admin_description_instructions_path, alert: "That was the way back to the built-in text: use the button for it.") if earlier.built_in?

      before = DescriptionInstruction.latest
      return unchanged("This text is in use already.") if same?(earlier, before)

      record = DescriptionInstruction.create!(earlier.wording.to_h.merge(model: earlier.model, action: "reused", reused_from: earlier, saved_by: current_admin.email))
      saved(record, "The text of #{earlier.created_at.utc.strftime('%Y-%m-%d %H:%M UTC')} is in use again.#{model_sentence(record, before)} No description was written again.")
    rescue ActiveRecord::RecordInvalid => e
      redirect_to admin_description_instructions_path, alert: "That text cannot be used again: #{e.record.errors.full_messages.to_sentence}"
    end

    # Back to the text in the code, which it follows from then on, and to
    # the model as configured.
    def built_in
      latest = DescriptionInstruction.latest
      return unchanged("The built-in text is in use already.") if latest.nil? || latest.built_in?

      record = DescriptionInstruction.create!(action: "built_in", saved_by: current_admin.email)
      saved(record, "The built-in text is in use again.#{model_sentence(record, latest)} No description was written again.")
    end

    private

    # The parts of the wording as they were typed, nothing else. A list or
    # a hash where a value belongs counts as missing.
    def typed_wording
      typed = params[:description_instruction]
      typed = typed.is_a?(ActionController::Parameters) ? typed.permit(*DescriptionInstruction::WORDING) : {}
      DescriptionInstruction::WORDING.index_with { |name| typed[name].is_a?(String) ? typed[name] : nil }
    end

    # The model as it was chosen: a name, or nothing for "as configured".
    def typed_model
      typed = params[:description_instruction]
      model = typed[:model] if typed.is_a?(ActionController::Parameters)
      model.is_a?(String) ? model : nil
    end

    # Whether a row says what the row in use says: the same wording and the
    # same choice of model ("as configured" is a choice of its own, also
    # where the model configured has the same name).
    def same?(row, latest) = row.wording == (latest&.wording || Ai::Prompts::ProductCopy::BUILT_IN) && row.model == latest&.model

    def model_sentence(record, before)
      if record.model then " The model: #{record.model}, for the descriptions and their translations."
      elsif before&.model then " The model is as configured again: #{FeedSettings.ai_content_model}."
      else ""
      end
    end

    # The row, its version and a model chosen go into the log, never the text.
    def saved(record, message)
      EventLog.info("description_instructions.saved", id: record.id, action: record.action, version: record.version, admin: current_admin.id, model: record.model)
      redirect_to admin_description_instructions_path, notice: message
    end

    def unchanged(message) = redirect_to(admin_description_instructions_path, notice: message)

    def load_page
      current = DescriptionInstruction.in_use
      @in_use = current.row
      @wording_in_use = current.wording
      @model_in_use = current.model
      @model_priced = Ai::PriceList.price_for(Ai::PROVIDER, @model_in_use).present?
      @prices = Ai::PriceList.current
      @history = paginate(DescriptionInstruction.includes(:reused_from).recent, per_page: 20)
      described = PreparedProduct.where.not(copy: nil)
      @descriptions = { written: described.count, corrected: described.where("'copy' = ANY (locked_fields)").count }
      # What the database knows of past calls; nothing is estimated here.
      @calls = %w[product_copy translation].index_with do |purpose|
        requests = AiRequest.where(purpose: purpose)
        { paid: requests.paid.count, cost: requests.paid.sum(:estimated_cost), cached: requests.where(status: "cached").count }
      end
      @ai_blocker = Imports::Pipeline.ai_blocker
    end
  end
end
