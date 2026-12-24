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
      # The try the whole file followed: its product is not among the rows.
      @try = InventoryFile.where(kind: "one_product", id: ...@file.id).where.not(checked_at: nil).recent.detect(&:worked?) if @file.whole?
      @rows = paginate(@file.rows, per_page: PER_PAGE)
    end

    # StoreMate's units no product is found for: those nobody looked at yet,
    # or all of them, the most free units first, a page at a time.
    def units
      @plan = InventoryFiles::Plan.new(list: list)
      @q = text_param(:q)
      @all = text_param(:show) == "all"
      words = @q.to_s.downcase
      found = (@all ? @plan.unplaced : @plan.unplaced_open).select { |entry| words.empty? || [ entry.title, entry.sku ].any? { |text| text.to_s.downcase.include?(words) } }
      @entries = page_of(found, InventoryConfirmation::PAGE)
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

      if kind == "units"
        row = maker.confirm_units(Array(params[:seen]).grep(String))
        redirect_to units_admin_shop_inventory_files_path(q: text_param(:q).presence), notice: "Saved: you looked at #{helpers.pluralize(row.shown_count, 'entry')}."
      else
        maker.confirm(kind, digest: text_param(:digest))
        redirect_to admin_shop_inventory_files_path(anchor: "looked-at-#{kind}"), notice: "Saved, with your name and the time."
      end
    end

    # The first line of the shop's own export.
    def header
      maker.save_header(params[:header_line].then { |line| line if line.is_a?(String) })
      redirect_to admin_shop_inventory_files_path(anchor: "columns"), notice: "Saved. The file is written with these names."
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
      back = if params[:id] then admin_shop_inventory_file_path(params[:id])
      elsif text_param(:kind) == "units" then units_admin_shop_inventory_files_path(q: text_param(:q).presence)
      else admin_shop_inventory_files_path
      end
      redirect_to back, alert: helpers.inventory_file_refusal(error.codes, missing: error.missing)
    end

    # A page of a list that is worked out and not a query, as #paginate gives it.
    def page_of(list, per_page)
      pages = [ (list.size / per_page.to_f).ceil, 1 ].max
      page = text_param(:page).to_i.clamp(1, pages)
      @pagination = { page: page, pages: pages, total: list.size, per_page: per_page }
      list.slice((page - 1) * per_page, per_page)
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
