# The `scan` gate's verdict on `bin/importmap audit`, separated from running it so it can be tested.
#
# `bin/importmap audit` posts the pinned packages to the npm registry's advisory endpoint, the one
# check in `bin/ci` that needs a remote host. A security gate reports on the code, never on whether
# its upstream is reachable (§14e): an outage there must not block every PR.
#
# Failing open is deliberately narrow: only the gem's own transport exception means "I could not
# ask". Anything else that exits non-zero still fails, including a silent crash. An unreachable run
# is reported loudly on stderr by `bin/importmap-audit`; Dependabot (weekly) is what notices new
# advisories meanwhile.
module ImportmapAudit
  # Matched by name because the audit runs in a subprocess. Narrow on purpose: matching on "npm" or
  # "timeout" in the output would tolerate an advisory whose text happens to contain either.
  TRANSPORT_ERROR = /Importmap::Npm::HTTPError/

  # :ok | :unreachable | :vulnerable
  #
  # A zero status wins over everything, including output naming the transport class: if the tool
  # exited 0, the audit ran.
  def self.verdict(status:, output:)
    return :ok if status.to_i.zero?
    return :unreachable if output.to_s.match?(TRANSPORT_ERROR)

    :vulnerable
  end
end
