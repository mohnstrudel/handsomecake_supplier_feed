module Admin
  # The page of a list that is shown: the one that was asked for, within the
  # pages there are, and what "admin/shared/_pagination" says of them (#to_h).
  Page = Data.define(:page, :pages, :total, :per_page) do
    # asked: what the address says, whatever that is.
    def self.of(asked, total:, per_page:)
      pages = [ (total / per_page.to_f).ceil, 1 ].max
      new(page: asked.to_i.clamp(1, pages), pages: pages, total: total, per_page: per_page)
    end

    def offset = (page - 1) * per_page

    # That page of a list that is worked out as a whole.
    def cut(list) = list.slice(offset, per_page).to_a
  end
end
