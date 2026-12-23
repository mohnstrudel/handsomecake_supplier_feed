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
      name = name.to_s.squish
      official_name = official_name.to_s.squish.presence
      official_name = nil if official_name && Imports::Names.title_key(official_name) == Imports::Names.title_key(name)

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
    def set_category(franchise, category, by:, categories: Shopify::References.new.categories, now: Time.current)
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

    # A person names the franchise. The old names stay as spellings, so that
    # it is still found under them.
    def rename(franchise, name:, official_name: nil)
      name = name.to_s.squish
      official_name = official_name.to_s.squish.presence
      official_name = nil if official_name && Imports::Names.title_key(official_name) == Imports::Names.title_key(name)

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
    def merge(franchise, into:)
      raise ArgumentError, "A franchise cannot be merged into itself." if franchise == into

      Franchise.transaction do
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

    def raise_taken(franchise, spelling)
      franchise.errors.add(:name, "\"#{spelling}\" is already a spelling of another franchise")
      raise ActiveRecord::RecordInvalid, franchise
    end
  end
end
