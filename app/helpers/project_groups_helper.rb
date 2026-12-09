# The project panels on the places (3D models, Laser, CNC, Design), and which a maker has folded.
#
# A fold is remembered per place in a cookie the server reads, so a closed panel is rendered closed,
# never shut by a script after paint (docs/invariants/design-system.md rule 7). One cookie per place
# (`groups_closed_<scope>`). Its value is the folded panels' keys joined by "." (a comma is not a
# cookie octet), each a project id or `none`; the server trusts nothing beyond that shape and at
# most CLOSED_MAX of them.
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
