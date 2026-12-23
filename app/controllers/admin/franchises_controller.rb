module Admin
  # The shop's franchises as the import knows them. A franchise a model
  # proposed holds its products back until a person confirms it, renames it
  # or says it is one the shop already has under another name.
  class FranchisesController < BaseController
    CATEGORY_NEEDED = "Not confirmed. Choose the category the shop files \"%s\" under: its products get their category and product type from it.".freeze
    NO_ENTRY = "The shop has no entry for it yet, and its products are not pushed until it has: create the entry in Shopify (Content, Metaobjects), " \
               "then read the shop's entries again on a product's page.".freeze
    NOT_READ = "Whether the shop has an entry for it is not known here: the shop's entries were not read yet.".freeze

    before_action :set_franchise, except: :index

    rescue_from ActiveRecord::RecordInvalid do |error|
      redirect_to admin_franchises_path, alert: error.record.errors.full_messages.to_sentence
    end

    def index
      @list = Admin::FranchiseList.new
    end

    # A new name, or (the form of the column "Category") the category a
    # person files the franchise under.
    def update
      values = params[:franchise].is_a?(ActionController::Parameters) ? params[:franchise] : {}
      return categorise(values[:category]) if values.key?(:category) && !values.key?(:name)

      directory.rename(@franchise, name: values[:name], official_name: values[:official_name])
      done("Renamed to \"#{@franchise.name}\".", @franchise)
    end

    # A person vouches for the franchise and files it under a category
    # (#115). It changes the app's own directory and nothing in the shop:
    # the message says what is left to do there.
    def confirm
      row = list.row(@franchise)
      category = text_param(:category)
      return redirect_to(admin_franchises_path, alert: CATEGORY_NEEDED % @franchise.name) if category.nil? && row.category.nil? && list.categories.any?

      Franchise.transaction do
        directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories) if category
        directory.confirm(@franchise)
      end
      done("\"#{@franchise.name}\" is confirmed in the app#{" and filed under \"#{@franchise.category}\"" if @franchise.category.present?}. #{in_the_shop(row)}", @franchise)
    end

    def merge
      target = Franchise.find_by(id: params[:target_id])
      return redirect_to(admin_franchises_path, alert: "Choose the franchise it belongs to.") if target.nil? || target == @franchise

      name = @franchise.name
      directory.merge(@franchise, into: target)
      done("\"#{name}\" is now a spelling of \"#{target.name}\".", target)
    end

    private

    def categorise(category)
      changed = directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories)
      message = changed ? "\"#{@franchise.name}\" is filed under \"#{@franchise.category}\"" : "\"#{@franchise.name}\" was filed under \"#{@franchise.category}\" already"
      done("#{message}. A product gets it where the shop's own products of the franchise do not say another; a dry run shows it.", @franchise)
    end

    # What the latest reading of the shop says of the franchise's entry: a
    # sentence that claims nothing the reading does not show.
    def in_the_shop(row)
      if row.entry then "The shop has the entry \"#{row.entry.name}\" for it."
      elsif list.read? then NO_ENTRY
      else NOT_READ
      end
    end

    def list = @list ||= Admin::FranchiseList.new

    def set_franchise
      @franchise = Franchise.find(params[:id])
    end

    def directory = Franchises::Directory.new

    # The products of the franchise stand differently now. Their titles
    # follow with their next preparation: nothing is run from here.
    def done(message, franchise)
      products = PreparedProduct.where(franchise_id: franchise.id).to_a
      products.each { |prepared| Imports::State.refresh!(prepared) }
      EventLog.info("franchise.changed", admin: current_admin.id, franchise: franchise.id, products: products.size)
      suffix = products.any? ? " #{products.size} prepared product(s) updated; a changed name reaches their titles with the next preparation." : ""
      redirect_to admin_franchises_path, notice: "#{message}#{suffix}"
    end
  end
end
