module TagsHelper
  # A tagged record's chip row: one .tag-chip link per tag, alphabetical, each to its /tags/:name
  # page. No tags renders nothing, not an empty <div>, so it is safe to call unconditionally.
  def tag_chips(record)
    return "".html_safe if record.tags.empty?
    tag.div(class: "tag-chips") do
      safe_join(record.tags.sort_by(&:name).map { |t| link_to t.name, tag_path(t.name), class: "tag-chip" })
    end
  end
end
