module Admin
  # The pages "Stock file" (#51; docs/SHOPIFY.md, "The stock file"): with one
  # file for Shopify's own inventory import a person sets the stock of the
  # products the supplier no longer lists to their own free units, else 0.
  #
  # The pages read the database only (InventoryFiles::Plan, through the list
  # of the page "Shop inventory"). An action makes a file, or keeps that a
  # person looked at something (InventoryFiles::Maker), and nothing else: no
  # request, no job, no push, no stock entry, nothing in the shop. The file
  # leaves the application as a download and in no other way.
  class InventoryFilesController < BaseController
    PER_PAGE = 50
    # How many products the choice for the try shows; a search finds the others.
    CHOICES = 10

    rescue_from InventoryFiles::Refused, with: :refused

    def index
      @plan = InventoryFiles::Plan.new(list: list)
      @q = text_param(:q)
      @choices = choices(@plan.products, @q)
      @files = paginate(InventoryFile.recent, per_page: 20).to_a
      @outcomes = InventoryFileRow.where(inventory_file_id: @files.map(&:id)).group(:inventory_file_id, :outcome).count
    end

    def show
      @file = InventoryFile.find(params[:id])
      @rows = paginate(@file.rows, per_page: PER_PAGE)
    end

    def create
      file = case text_param(:kind)
      when "whole" then maker.whole
      when "one_product" then maker.one_product(ShopProduct.gid(text_param(:product).to_s[/\A\d+\z/]))
      else return redirect_to(admin_shop_inventory_files_path, alert: "Choose a product first.")
      end
      made(file)
    end

    def reverse
      made(maker.reverse(InventoryFile.find(params[:id])))
    end

    def download
      file = InventoryFile.find(params[:id])
      text = maker.text(file)
      EventLog.info("inventory.file_downloaded", file: file.id, admin: current_admin.id)
      send_data text, type: "text/csv; charset=utf-8", filename: helpers.inventory_file_name(file)
    end

    def looked_at
      kind = text_param(:kind)
      return redirect_to(admin_shop_inventory_files_path, alert: "Nothing was saved.") unless InventoryConfirmation::KINDS.include?(kind)

      maker.confirm(kind, digest: text_param(:digest))
      redirect_to admin_shop_inventory_files_path(anchor: "looked-at-#{kind}"), notice: "Saved, with your name and the time. It counts until something new appears in that list."
    end

    def confirm_others
      file = InventoryFile.find(params[:id])
      saved = file.confirm_others!(by: current_admin.email, checked_reading_id: text_param(:reading).to_i)
      EventLog.info("inventory.others_confirmed", file: file.id, admin: current_admin.id) if saved
      redirect_to admin_shop_inventory_file_path(file), **(saved ? { notice: "Saved, with your name and the time." } : { alert: "Not saved: the check had another result by then. Look at it again." })
    end

    private

    def list = InventoryList.new({})
    def maker = InventoryFiles::Maker.new(by: current_admin.email, list: -> { list })

    def made(file)
      redirect_to admin_shop_inventory_file_path(file), notice: "The file is ready. Look through it, then download it. Nothing has changed in the shop."
    end

    def refused(error)
      back = params[:id] ? admin_shop_inventory_file_path(params[:id]) : admin_shop_inventory_files_path
      redirect_to back, alert: helpers.inventory_file_refusal(error.codes)
    end

    # Those with an open order first: they show most about how Shopify counts.
    def choices(products, search)
      words = search.to_s.downcase
      found = products.select { |product| words.empty? || product.title.downcase.include?(words) || product.rows.any? { |row| row.sku.to_s.downcase.include?(words) } }
      @found = found.size
      found.sort_by.with_index { |product, index| [ product.committed.positive? ? 0 : 1, index ] }.first(CHOICES)
    end
  end
end
