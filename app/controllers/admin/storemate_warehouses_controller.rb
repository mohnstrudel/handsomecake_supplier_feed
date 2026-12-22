module Admin
  # Which of StoreMate's warehouses count as the owner's stock (#107): the
  # decisions of the form on an upload's page. They hold for every upload,
  # the one in use as well, until a person changes them.
  class StoremateWarehousesController < BaseController
    def update
      Stock::Storemate::Lock.with_upload_lock do |acquired|
        next redirect_back_or_to admin_storemate_uploads_path, alert: Stock::Storemate::Intake::BUSY unless acquired

        decided = StoremateWarehouse.decide!(choices, by: current_admin.email)
        decided.each { |warehouse| EventLog.info("stock.warehouse_decided", warehouse: warehouse.id, counts: warehouse.counts) }
        redirect_back_or_to admin_storemate_uploads_path, notice: decided.any? ? "The warehouses were saved." : "No decision changed."
      end
    end

    private

    # { name => "true" or "false" } as the form sends them; anything else is left out.
    def choices
      given = params[:warehouses]
      return {} unless given.is_a?(ActionController::Parameters)

      given.values.grep(ActionController::Parameters).to_h { |entry| [ entry[:name].to_s, entry[:counts].to_s ] }
    end
  end
end
