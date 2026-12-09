# THE PROJECT PANELS ON THE FOUR PLACES (3D models, Laser, CNC, Design; 2026-12-08), and which of them
# a maker has folded. `files/_project_groups` draws them; `groups_controller.js` writes the cookie.
#
# A FOLD IS REMEMBERED PER PLACE IN A COOKIE THE SERVER READS, the shell's rule for state a page must
# draw in its first byte (docs/invariants/design-system.md rule 7): a closed panel is rendered closed,
# never opened by the HTML and shut by a script after paint. One cookie per place
# (`groups_closed_<scope>`), so folding Lamp on Laser leaves it open on Design. Its value is the
# folded panels' keys joined by "." (a comma is not a cookie octet), each a project id or `none` for
# "Not in a project"; the server trusts nothing beyond that shape, and at most CLOSED_MAX of them.
module ProjectGroupsHelper
  CLOSED_COOKIE_PREFIX = "groups_closed_".freeze
  # The script keeps the same bound (groups_controller.js MAX_KEYS), so the cookie never grows past it.
  CLOSED_MAX = 200
  CLOSED_KEY = /\A(?:\d{1,12}|none)\z/

  def project_group_key(project) = project ? project.id.to_s : "none"

  def project_group_cookie(scope) = "#{CLOSED_COOKIE_PREFIX}#{scope}"

  def closed_project_groups(scope)
    cookies[project_group_cookie(scope)].to_s.split(".").grep(CLOSED_KEY).first(CLOSED_MAX).to_set
  end
end
