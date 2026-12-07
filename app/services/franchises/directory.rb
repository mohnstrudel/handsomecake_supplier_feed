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

    def add_character(franchise, name, origin:)
      name = name.to_s.squish
      key = Imports::Names.person_key(name)
      return nil if key.blank?

      FranchiseCharacter.create_with(name: name, origin: origin).find_or_create_by!(franchise: franchise, name_key: key)
    rescue ActiveRecord::RecordNotUnique
      FranchiseCharacter.find_by(franchise: franchise, name_key: key)
    end
  end
end
