module Franchises
  # Finds a franchise again under any of its spellings, and remembers new
  # ones. A franchise is never created twice because a supplier or a model
  # wrote its name a little differently: every spelling is an alias, and an
  # alias belongs to one franchise only.
  class Directory
    # Every name a title may carry, for a model to choose from.
    def names
      Franchise.order(:name).pluck(:name)
    end

    def find(name)
      key = Imports::Names.title_key(name)
      return nil if key.blank?

      FranchiseAlias.includes(:franchise).find_by(name_key: key)&.franchise
    end

    # The franchise a character belongs to, if the directory knows exactly
    # one such franchise. Two franchises with a character of that name say
    # nothing.
    def find_by_character(name)
      key = Imports::Names.person_key(name)
      return nil if key.blank?

      ids = FranchiseCharacter.where(name_key: key).distinct.pluck(:franchise_id)
      ids.one? ? Franchise.find(ids.first) : nil
    end

    # The franchise of that name, created if no spelling of it is known.
    # name: what stands in a title. official_name: the full title, if it is
    # a different one. Both become aliases.
    def register(name:, origin:, official_name: nil, status: "proposed", confidence: nil, evidence: {})
      name, official_name = spelled(name, official_name)
      Franchise.transaction(requires_new: true) do
        franchise = find(name) || (official_name && find(official_name))
        franchise ||= Franchise.create!(name: name, official_name: official_name, origin: origin, status: status, confidence: confidence, evidence: evidence)
        [ name, official_name ].compact.each { |spelling| add_alias(franchise, spelling) }
        franchise
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      # Another process registered it in the same moment.
      find(name) || raise
    end

    # false when the spelling already belongs to another franchise.
    def add_alias(franchise, name)
      name = name.to_s.squish
      key = Imports::Names.title_key(name)
      return false if key.blank?

      existing = FranchiseAlias.find_by(name_key: key)
      return existing.franchise_id == franchise.id if existing

      # In a savepoint: a spelling another process took in the same moment
      # must not end the transaction this is called in.
      FranchiseAlias.transaction(requires_new: true) { FranchiseAlias.create!(franchise: franchise, name: name, name_key: key) }
      true
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      FranchiseAlias.find_by(name_key: key)&.franchise_id == franchise.id
    end

    # A person vouches for the franchise: it is one the import may use.
    # Whether the shop has an entry for it is another matter (the reading
    # of the shop's references links one, Franchises::ShopSync).
    def confirm(franchise)
      franchise.update!(status: "confirmed")
      franchise
    end

    # A person files the franchise under one of the shop's categories
    # (#115): their value, kept with the franchise, which gives its products
    # their category and product type where the shop's own products do not
    # say (Shopify::ProductPlan#category). Only a category of the latest
    # reading is taken (Shopify::References#categories): none is built in.
    # false when the franchise had that category already.
    def set_category(franchise, category, by:, categories: Shopify::References.latest.categories, now: Time.current)
      category = category.to_s.squish
      unless categories.include?(category)
        franchise.errors.clear
        franchise.errors.add(:category, category.empty? ? "is missing: choose one of the shop's" : "\"#{category}\" is not one of the shop's categories")
        raise ActiveRecord::RecordInvalid, franchise
      end
      return false if franchise.category == category

      franchise.update!(category: category, category_set_by: by.to_s, category_set_at: now)
      true
    end

    # What a save of the sorting did: the franchises it wrote, and those it
    # left as another person had sorted them meanwhile.
    Sorting = Data.define(:changed, :kept)

    # A person sorts franchises into main and side (#121; owner,
    # 2026-12-23: "Ja, so eine Einstellung pro Franchise finde ich gut."):
    # their word, kept with the franchise with who and when, read through
    # Imports::Standing. standings: { franchise ID => "main" or "side" },
    # what the form sent for each franchise it showed; shown: { franchise
    # ID => the standing the page showed for it, "" where nobody had sorted
    # it }. All or nothing: a value that is neither refuses the save.
    #
    # Only a person's word is written, never a page's age:
    # * a row the person left as the page showed it is not written, so a
    #   page loaded earlier does not put back what another person changed
    #   since;
    # * a row the page showed as not sorted is written with the value the
    #   form sent (the proposal the page preselected, or what the person
    #   chose instead), unless somebody sorted it otherwise meanwhile: then
    #   it stays, and is returned among `kept`.
    # A franchise that has the standing already keeps who said it.
    def sort(standings, shown:, by:, now: Time.current)
      standings = standings.to_h.transform_keys(&:to_i)
      shown = shown.to_h.transform_keys(&:to_i)
      changed, kept = [], []
      Franchise.transaction do
        Franchise.where(id: standings.keys).order(:id).lock.each do |franchise|
          chosen = standings[franchise.id].to_s
          seen = shown[franchise.id].to_s
          invalid!(franchise) unless Imports::Standing::VALUES.include?(chosen)
          next if chosen == seen
          next kept << franchise if seen.empty? && franchise.sorted? && franchise.standing != chosen

          changed << franchise if set_standing(franchise, chosen, by: by, now: now)
        end
      end
      Sorting.new(changed: changed, kept: kept)
    end

    # One franchise, as "Confirm" sets it. false when it had that standing.
    def set_standing(franchise, standing, by:, now: Time.current)
      by = by.to_s.presence or raise ArgumentError, "A sorting needs a name."
      standing = standing.to_s
      invalid!(franchise) unless Imports::Standing::VALUES.include?(standing)
      return false if franchise.standing == standing

      franchise.update!(standing: standing, standing_set_by: by, standing_set_at: now)
      true
    end

    # The shop's entry is the franchise's (#115): the link, the shop's
    # spelling as another one of the franchise, and the entry's row in the
    # stored references, so that the next plan finds it without another
    # reading. What a reading of the references does for an entry of the
    # franchise's name (Franchises::ShopSync), without a request: for the
    # entry the app has just created or found in the shop
    # (Franchises::ShopEntry), and for the one a person says it is (the
    # page "Franchises"). created: whether the app created the entry.
    def link_entry(franchise, id:, name:, type:, handle: nil, created: false, now: Time.current)
      Franchise.transaction do
        franchise.update!(shopify_metaobject_id: id)
        add_alias(franchise, name)
        Shopify::References.add_entry(type: type, shop_id: id, handle: handle, name: name, created: created, now: now) unless ShopReference.exists?(shop_id: id)
      end
      franchise
    end

    # A person says the entry the franchise is linked to is gone from the
    # shop (deleted there): the franchise is without an entry again, and
    # the page offers what it offers for one. Nothing is sent, and a new
    # entry is created only after the shop was read (Franchises::ShopEntry).
    def unlink_entry(franchise)
      franchise.update!(shopify_metaobject_id: nil)
      franchise
    end

    # A person names the franchise. The old names stay as spellings, so that
    # it is still found under them.
    def rename(franchise, name:, official_name: nil)
      name, official_name = spelled(name, official_name)
      Franchise.transaction do
        franchise.update!(name: name, official_name: official_name)
        [ name, official_name ].compact.each do |spelling|
          add_alias(franchise, spelling) or raise_taken(franchise, spelling)
        end
      end
      franchise
    end

    # A proposed franchise turns out to be one the directory already has:
    # its spellings, characters and products go over, and it is removed.
    # The category a person chose for it goes over too where the remaining
    # franchise has none: their word is not lost with the row. So does main
    # or side (#121): the remaining franchise keeps its own, and where
    # nobody sorted it, it takes the merged one's with who said it and
    # when. Otherwise merging the only main franchise away would end the
    # distance of side products without anybody saying so.
    def merge(franchise, into:)
      raise ArgumentError, "A franchise cannot be merged into itself." if franchise == into

      Franchise.transaction do
        if into.category.blank? && franchise.category.present?
          into.update!(category: franchise.category, category_set_by: franchise.category_set_by, category_set_at: franchise.category_set_at)
        end
        if !into.sorted? && franchise.sorted?
          into.update!(standing: franchise.standing, standing_set_by: franchise.standing_set_by, standing_set_at: franchise.standing_set_at)
        end
        FranchiseAlias.where(franchise_id: franchise.id).update_all(franchise_id: into.id)
        known = FranchiseCharacter.where(franchise_id: into.id).pluck(:name_key)
        FranchiseCharacter.where(franchise_id: franchise.id).where.not(name_key: known).update_all(franchise_id: into.id)
        # The same franchise under another row: origin and locks of the field stay as they are.
        PreparedProduct.where(franchise_id: franchise.id).update_all(franchise_id: into.id, updated_at: Time.current)
        franchise.reload.destroy!
      end
      into
    end

    def add_character(franchise, name, origin:)
      name = name.to_s.squish
      key = Imports::Names.person_key(name)
      return nil if key.blank?

      FranchiseCharacter.create_with(name: name, origin: origin).find_or_create_by!(franchise: franchise, name_key: key)
    rescue ActiveRecord::RecordNotUnique
      FranchiseCharacter.find_by(franchise: franchise, name_key: key)
    end

    private

    # The two names as they are kept: an official name that says the same as
    # the name is none.
    def spelled(name, official_name)
      name = name.to_s.squish
      official_name = official_name.to_s.squish.presence
      official_name = nil if official_name && Imports::Names.title_key(official_name) == Imports::Names.title_key(name)
      [ name, official_name ]
    end

    def invalid!(franchise)
      franchise.errors.clear
      franchise.errors.add(:base, "Choose main or side for \"#{franchise.name}\"")
      raise ActiveRecord::RecordInvalid, franchise
    end

    def raise_taken(franchise, spelling)
      franchise.errors.add(:name, "\"#{spelling}\" is already a spelling of another franchise")
      raise ActiveRecord::RecordInvalid, franchise
    end
  end
end
