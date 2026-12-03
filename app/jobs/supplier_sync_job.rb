# Starts a synchronisation from the admin interface. The scheduled path is the
# rake task (Heroku Scheduler); both go through Synchronization::Runner and
# therefore share the per-supplier lock.
class SupplierSyncJob < ApplicationJob
  queue_as :default

  def perform(supplier_id, mode: "incremental", options: {})
    supplier = Supplier.active.find_by(id: supplier_id) or return
    Synchronization::Runner.new(supplier, mode: mode, trigger: "admin", options: options).call
  end
end
