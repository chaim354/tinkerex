# frozen_string_literal: true

# Project kinds are gone (spec 2026-12-11). A kind's preset hid panels on any project whose stored
# layout had no `hidden` key, on the maker's page and on the public page, feed, bundle and BOM CSV
# alike. Dropping the column alone would show those panels to visitors. So the preset is written
# into each such project's own layout first, and only then does the column go.
#
# The preset also ordered an electronics project's panels (schematics and wiring first), including
# the ones a stored order did not name, so that order is completed in the row too.
#
# HIDDEN and ELECTRONICS_ORDER are Project::Kind::PRESETS and Project::PANELS as they stood on
# 2026-12-15, copied here on purpose: a migration must not read a constant that later code changes.
# `down` restores the column with its default. The kinds themselves are not restored.
class DropProjectKind < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  HIDDEN = {
    "laser" => %w[bom wiring releases sheets],
    "print" => %w[wiring releases sheets],
    "cnc" => %w[bom wiring releases],
    "electronics" => %w[sheets]
  }.freeze
  ELECTRONICS_ORDER = %w[readme attachments photos schematics wiring models build_log tasks bom
                         releases sheets calculations].freeze

  def up
    Project.reset_column_information
    Project.where(kind: HIDDEN.keys).find_each do |project|
      panels = project.panels.is_a?(Hash) ? project.panels.dup : {}
      panels["hidden"] = HIDDEN.fetch(project.kind) unless panels.key?("hidden")
      panels["order"] = electronics_order(panels["order"]) if project.kind == "electronics"
      project.update_columns(panels:) unless panels == project.panels
    end
    remove_column :projects, :kind
  end

  def down
    add_column :projects, :kind, :string, default: "other", null: false
  end

  private

  # A stored order named some fixed panels and left the rest to the preset, which placed them
  # after it in the electronics order (wiring before the log, say). With the preset gone the code
  # places them in Project::PANELS order instead, so the stored order is completed here and the
  # page keeps its order. No stored order at all is the electronics order whole.
  def electronics_order(stored)
    stored = Array(stored)
    stored + (ELECTRONICS_ORDER - stored)
  end
end
