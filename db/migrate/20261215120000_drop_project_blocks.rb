# frozen_string_literal: true

# Content blocks are gone (spec 2026-12-11). Three steps, in this order:
#   1. A project's text and link blocks are copied into one Log entry, because that text exists
#      nowhere else. Image and file blocks are not: the file each showed is still in the folder.
#   2. `block:` keys leave every stored layout.
#   3. The table is dropped.
# `down` rebuilds the empty table so the schema can be walked back. The rows are not restored.
class DropProjectBlocks < ActiveRecord::Migration[8.1]
  class Block < ActiveRecord::Base
    self.table_name = "project_blocks"
    self.inheritance_column = nil
  end

  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  class Entry < ActiveRecord::Base
    self.table_name = "build_log_entries"
    self.inheritance_column = nil
  end

  # The app stores a build log body as a bare HTML fragment in `body`, keyed by the class name and
  # `name: "body"` (BuildLogEntry's `has_rich_text :body`), with no wrapper element: measured.
  class RichText < ActiveRecord::Base
    self.table_name = "action_text_rich_texts"
    self.inheritance_column = nil
  end

  RESCUED = %w[text link].freeze
  LEAD = "Content blocks were removed from project pages. This is what this page's text and " \
         "link blocks held."
  KEY_PREFIX = "block:"

  def up
    rescue_written_text
    strip_block_keys
    drop_table :project_blocks
  end

  def down
    create_table :project_blocks do |t|
      t.text :body
      t.string :caption
      t.string :heading
      t.string :key, null: false
      t.string :kind, null: false
      t.string :line
      t.string :node_id
      t.integer :project_id, null: false
      t.string :url
      t.integer :user_id, null: false
      t.timestamps
      t.index [ :project_id, :key ], unique: true
      t.index [ :user_id, :project_id ]
    end
    add_foreign_key :project_blocks, :users
  end

  # The lines one project's blocks become, as plain text.
  def self.lines_for(blocks)
    blocks.flat_map do |b|
      if b.kind == "link"
        [ [ b.heading, b.url ].compact_blank.join(": "), b.line ]
      else
        [ b.heading, b.body ]
      end
    end.compact_blank
  end

  # Escaped first, so a "<" a maker wrote stays a "<" in the entry and never becomes markup.
  def self.html_for(lines)
    parts = ([ LEAD ] + lines).map { |l| ERB::Util.html_escape(l).gsub(/\r?\n/, "<br>") }
    "<div>#{parts.join("<br><br>")}</div>"
  end

  private

  def rescue_written_text
    Block.where(kind: RESCUED).order(:project_id, :id).group_by(&:project_id).each do |project_id, blocks|
      lines = self.class.lines_for(blocks)
      next if lines.empty?

      now = Time.current
      entry = Entry.create!(project_id:, user_id: blocks.first.user_id, entry_type: "note",
                            logged_at: now, created_at: now, updated_at: now)
      RichText.create!(record_type: "BuildLogEntry", record_id: entry.id, name: "body",
                       body: self.class.html_for(lines), created_at: now, updated_at: now)
    end
  end

  def strip_block_keys
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash)

      cleaned = panels.to_h do |name, value|
        case value
        when Array then [ name, value.reject { |k| k.to_s.start_with?(KEY_PREFIX) } ]
        when Hash then [ name, value.reject { |k, _| k.to_s.start_with?(KEY_PREFIX) } ]
        else [ name, value ]
        end
      end
      project.update_columns(panels: cleaned) unless cleaned == panels
    end
  end
end
