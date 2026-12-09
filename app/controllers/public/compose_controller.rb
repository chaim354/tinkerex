module Public
  # The compose generator (/install/compose): a prospective self-hoster fills in their folder, port,
  # user and mail, and the browser builds their docker-compose.yml.
  #
  # Public because it must render for a visitor with no account on every deployment, and the
  # namespace's guard (architecture_invariants_test.rb) proves it never reads the session.
  #
  # It sends the template and receives nothing: Tinkerex::ComposeTemplate reads the docker-compose.yml
  # this image was built from, and the visitor's values never come back here.
  class ComposeController < BaseController
    def show
      @template = Tinkerex::ComposeTemplate.new
    end
  end
end
