module Admin
  # What the panel "Catalogue walk" of the synchronisation page shows (#114,
  # part 2; docs/ARCHITECTURE.md, "The catalogue walk"): per supplier the
  # latest walk, the latest complete one, and whether "not on the catalogue"
  # can be said of anything. From the database alone. It starts, stops and
  # resumes nothing: bin/rails suppliers:catalogue does.
  class CatalogueWalks
    Row = Data.define(:supplier, :walk, :complete, :absence_known) do
      # The complete walk the three counts are of: the latest walk itself, or
      # the one before it while a later walk is not complete.
      def counted = walk&.complete? ? walk : complete

      # How many days ago the latest complete walk ended.
      def age_in_days(now = Time.current) = complete && ((now - complete.completed_at) / 1.day).floor
    end

    def initialize(suppliers, now: Time.current)
      @suppliers = suppliers
      @now = now
    end

    def rows
      @suppliers.map do |supplier|
        Row.new(
          supplier: supplier, walk: CatalogWalk.latest_for(supplier), complete: CatalogWalk.latest_complete_for(supplier),
          absence_known: CatalogWalk.absence_basis(supplier, now: @now).present?
        )
      end
    end
  end
end
