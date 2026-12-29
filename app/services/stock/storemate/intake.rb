module Stock
  module Storemate
    # Reads StoreMate's purchases export and, where it was given, the file of
    # the units sold and not linked yet, and keeps them as the preview
    # (StoremateUpload; docs/SHOPIFY.md, "StoreMate's export"). The preview
    # before it is discarded.
    #
    # It works in the request that uploads the files. They are read from the
    # request's own temporary files, which are gone when it ends, and nothing
    # of them is handed on: no job, no cache, no session. It asks nobody, and
    # writes no purchase and no stock.
    class Intake
      SLICE = 500
      BUSY = "Another upload is being read. Try again.".freeze

      def initialize(by:)
        @by = by
      end

      # The two files as the form sent them. Returns the upload, or raises Refused.
      def call(purchases:, sales: nil)
        raise Refused.new("no_file", "Choose StoreMate's purchases export.") unless file?(purchases)

        export = read(purchases, Export, "file")
        unlinked = read(sales, UnlinkedSales, UnlinkedSales::NAME) if file?(sales)
        upload = store(export, unlinked)
        EventLog.info("stock.storemate_read", upload: upload.id, purchases: upload.purchases_count, unreadable: upload.unreadable_count, sales_given: upload.sales_given)
        upload
      rescue Refused => e
        EventLog.info("stock.storemate_refused", reason: e.code)
        raise
      end

      private

      def file?(given) = given.respond_to?(:read) && given.respond_to?(:size)

      # An error nobody foresaw refuses the file by the name of its class:
      # its message, and its cause, may hold a cell.
      def read(file, reader, name)
        reader.open(file)
      rescue Refused
        raise
      rescue StandardError => e
        raise Refused.new("error", "The #{name} could not be read (#{e.class.name})."), cause: nil
      end

      def store(export, unlinked)
        Lock.with_upload_lock do |acquired|
          raise Refused.new("busy", BUSY) unless acquired

          StoremateUpload.transaction do
            StoremateUpload.preview&.discard!
            upload = StoremateUpload.create!(
              uploaded_by: @by, purchases_count: export.rows.size, unreadable_count: export.unreadable.size, unreadable: export.unreadable.first(StoremateUpload::UNREADABLE_LISTED),
              newest_purchase_on: export.rows.map { |row| row[:purchased_on] }.max,
              sales_given: !unlinked.nil?, unlinked_sales: unlinked&.units || {}, sales_exported_at: unlinked&.exported_at
            )
            export.rows.each_slice(SLICE) { |rows| StorematePurchase.insert_all!(rows.map { |row| row.merge(storemate_upload_id: upload.id) }) }
            TableStatistics.refresh!(StorematePurchase)
            upload
          end
        end
      end
    end
  end
end
