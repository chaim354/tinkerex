# Which subfolder of `Projects/<slug>/` a file belongs in.
#
# The map is per user: `folder_for(user, name)` reads `FilingRule::Lookup.for(user)`, the user's
# own rows, seeded once from ROLE_FOLDERS and edited at /settings/shelves. ROLE_FOLDERS is keyed
# on role, derived from the one vocabulary (`FileAttachment::ROLE_BY_EXT`), never a second
# hand-written ext => folder hash that could drift from it; `FilingRule::Lookup.seed!` turns it
# into one row per extension.
#
# The answer comes from the filename, never a stored `role` column: a file can be swept before any
# attachment row exists, and a stored role can trail the vocabulary by up to a day.
#
# `default_folder_for` fetches with no default on purpose: an unmapped role is a code bug and must
# be loud. That raise is normally unreachable until an extension is wired to the new role, so the
# totality test in test/models/project/folders_test.rb is what catches the gap.
# `folder_for` defaulting to "other" is different: an extension with no rule in a user's map is
# routine, and "other" is the honest per-user answer.
#
# Folder names are not ROLE_LABELS and must not be derived from them: a wording tweak to a label
# must never rename a directory on someone's NAS. Some are deliberately plainer words (`cnc`,
# `design`, `cad`), and some folders take several roles (`docs`, `cnc`). Every seed folder must
# pass FilingRule's own validation, which the totality test checks.
module Project::Folders
  module_function

  # The library folder every project's own folder lives under: `Projects/<slug>/`.
  #
  # project_folders_test.rb scans Project, Project::Intake and Project::Discovery for a bare
  # "Projects" literal, whether or not each reads ROOT, because those are the files that handle
  # project folder paths. Keep a file on that list even after it stops reading the constant.
  ROOT = "Projects".freeze

  ROLE_FOLDERS = {
    "gcode"          => "cnc",
    # Same folder as `gcode`, on purpose: a MillMage project and the toolpath it exports belong
    # side by side. The seed's shelf list is `ROLE_FOLDERS.values.uniq`, so this adds no card.
    "cnc_design"     => "cnc",
    "laser"          => "laser",
    "vector"         => "design",
    "model"          => "models",
    "cad_source"     => "cad",
    "code"           => "code",
    "instructions"   => "docs",
    "document"       => "docs",
    "spreadsheet"    => "docs",
    "image"          => "images",
    "source_archive" => "archives",
    # The board's fabrication set (Gerbers, drill files, `.gbrjob`) in one folder, since a board
    # house is handed a directory. `pcb` rather than `gerber` because it holds the drill files too.
    "pcb"            => "pcb",
    "other"          => "other"
  }.freeze

  # Where a file goes when the user's rules name nothing for its extension, and so the one
  # subfolder the intake sweep looks back into: a file in `other/` whose extension now has a rule
  # is re-sorted (Project::Intake.resortable?; docs/invariants/project-intake.md).
  OTHER = ROLE_FOLDERS.fetch("other")

  # The pure function, with no user in hand. Used by `FilingRule::Lookup.seed!`, which cannot ask
  # the map it is about to build.
  def default_folder_for(name)
    ROLE_FOLDERS.fetch(FileAttachment.role_for(name))
  end

  # The per-user lookup: seeds the map on first read, answers from the user's edited map after,
  # and "other" for an extension with no rule.
  #
  # Not for large loops: it costs a query pair per call. Project::Intake#place keeps its own
  # memoized rules hash for that reason.
  def folder_for(user, name)
    FilingRule::Lookup.for(user).fetch(ext_of(name), OTHER)
  end

  # The same extraction FileAttachment.role_for uses, so an extension reads identically whether it
  # becomes a role or is looked up in a per-user rules hash.
  def ext_of(name)
    File.extname(name.to_s).downcase.delete(".")
  end
end
