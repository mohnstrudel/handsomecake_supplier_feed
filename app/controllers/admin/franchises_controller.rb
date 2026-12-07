module Admin
  # The shop's franchises as the import knows them. A franchise a model
  # proposed holds its products back until a person confirms it, renames it
  # or says it is one the shop already has under another name.
  class FranchisesController < BaseController
    before_action :set_franchise, except: :index

    rescue_from ActiveRecord::RecordInvalid do |error|
      redirect_to admin_franchises_path, alert: error.record.errors.full_messages.to_sentence
    end

    def index
      @franchises = Franchise.includes(:aliases, :characters).order(Arel.sql("CASE status WHEN 'proposed' THEN 0 ELSE 1 END, lower(name)")).to_a
      @products = PreparedProduct.where.not(franchise_id: nil).group(:franchise_id).count
    end

    def update
      directory.rename(@franchise, name: params.dig(:franchise, :name), official_name: params.dig(:franchise, :official_name))
      done("Renamed to \"#{@franchise.name}\".", @franchise)
    end

    def confirm
      directory.confirm(@franchise)
      done("\"#{@franchise.name}\" is a franchise of the shop now.", @franchise)
    end

    def merge
      target = Franchise.find_by(id: params[:target_id])
      return redirect_to(admin_franchises_path, alert: "Choose the franchise it belongs to.") if target.nil? || target == @franchise

      name = @franchise.name
      directory.merge(@franchise, into: target)
      done("\"#{name}\" is now a spelling of \"#{target.name}\".", target)
    end

    private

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
