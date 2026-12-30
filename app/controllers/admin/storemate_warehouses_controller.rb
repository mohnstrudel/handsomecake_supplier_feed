module Admin
  # Which of StoreMate's warehouses count as the owner's stock (#107): the
  # decisions of the form on an upload's page, by the name, and of the one for
  # the readings of the API, by StoreMate's number (#21). They hold for
  # every upload, or every reading, until a person changes them.
  class StoremateWarehousesController < BaseController
    def update
      Stock::Storemate::Lock.with_upload_lock do |acquired|
        next redirect_back_or_to admin_storemate_uploads_path, alert: Stock::Storemate::Intake::BUSY unless acquired

        decided = StoremateWarehouse.decide!(choices(:name), by: current_admin.email) + StoremateWarehouse.decide_numbers!(choices(:number), by: current_admin.email)
        decided.each { |warehouse| EventLog.info("stock.warehouse_decided", warehouse: warehouse.id, counts: warehouse.counts) }
        redirect_back_or_to admin_storemate_uploads_path, notice: decided.any? ? "The warehouses were saved." : "No decision changed."
      end
    end

    private

    # { name or number => "true" or "false" } as the form sends them; anything else is left out.
    def choices(key)
      given = params[:warehouses]
      return {} unless given.is_a?(ActionController::Parameters)

      given.values.grep(ActionController::Parameters).select { |entry| entry.key?(key) }.to_h { |entry| [ entry[key].to_s, entry[:counts].to_s ] }
    end
  end
end
