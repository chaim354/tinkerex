require "csv"

# A free-form spreadsheet on a project — cut lists, cost math, measurements. The whole workbook
# lives in one JSON blob rather than a normalized cells table: a sheet is read and written whole
# by the grid, nothing queries across cells, and the single-user scale this targets never makes
# the blob the bottleneck. If it ever does, a cells table slots in behind the same controller.
class Sheet < ApplicationRecord
  belongs_to :user
  belongs_to :project

  DEFAULT_ROWS    = 20
  DEFAULT_COLUMNS = 6

  # The blob is embedded into the page HTML on every view, untruncated, so this bounds the page.
  # About 4.5x a large plausible sheet (1000 rows x 20 columns). A byte size rather than row and
  # column caps: it is the quantity that hurts, and shape caps reject legitimate sheets.
  MAX_DATA_BYTES = 1_048_576

  validates :name, presence: true
  validate  :project_belongs_to_user
  validate  :data_within_size_limit

  # A..Z, then AA, AB, ... Not `("A".."Z").first(columns)`: Range#first silently returns fewer than
  # asked past Z.
  def self.column_title(index)
    title = +""
    n = index
    loop do
      title.prepend((("A".ord + (n % 26))).chr)
      n = n / 26 - 1
      break if n.negative?
    end
    title
  end

  # A blank workbook, spreadsheet-conventional A/B/C column titles.
  def self.blank_data(rows: DEFAULT_ROWS, columns: DEFAULT_COLUMNS)
    {
      "columns" => Array.new(columns) { |i| { "title" => column_title(i), "width" => 120 } },
      "cells"   => Array.new(rows) { Array.new(columns, "") }
    }
  end

  # Defensive readers, total over the element shapes their consumers assume. `data` is written by
  # the browser and permitted whole, so a malformed blob must render an empty grid rather than 500
  # the page; checking only the outer shape is not enough, since `to_csv` calls `c["title"]` on
  # every column entry.
  #
  # A row of the wrong shape is normalised to `[]`, never dropped: the project page shows
  # `cells.size` as "N rows", and dropping would silently shrink it.
  #
  # `grep(Hash)` is safe only because this reads the cast attribute: `ActionController::Parameters`
  # is not a Hash, so reading `sheet_params[:data]` directly would yield silently empty `columns`.
  def cells   = data.is_a?(Hash) && data["cells"].is_a?(Array) ? data["cells"].map { |r| r.is_a?(Array) ? r : [] } : []
  def columns = data.is_a?(Hash) && data["columns"].is_a?(Array) ? data["columns"].grep(Hash) : []

  # Exports what is STORED, which means a formula exports as `=A1*B1`, not as its result. That is
  # the intent: the export is the sheet, not a snapshot of its output.
  def to_csv
    CSV.generate do |csv|
      csv << columns.map { |c| c["title"].to_s }
      cells.each { |row| csv << row.map(&:to_s) }
    end
  end

  private

  def project_belongs_to_user
    unless Project.exists?(id: project_id, user_id: user_id)
      errors.add(:project_id, "must reference your own project")
    end
  end

  # Deliberately says nothing about shape: the readers defend at render time, and rejecting a
  # malformed blob here would turn a recoverable empty grid into a save the user cannot complete.
  #
  # Raw delimited bytes, not number_to_human_size: autosave grows a sheet a few bytes at a time, so
  # the first rejection is just over the cap, and a rounded size would read "1 MB; limit 1 MB".
  def data_within_size_limit
    return if data.nil?
    size = data.to_json.bytesize
    return if size <= MAX_DATA_BYTES
    errors.add(:data, "is too large (#{ActiveSupport::NumberHelper.number_to_delimited(size)} bytes; " \
                      "limit #{ActiveSupport::NumberHelper.number_to_delimited(MAX_DATA_BYTES)} bytes)")
  end
end
