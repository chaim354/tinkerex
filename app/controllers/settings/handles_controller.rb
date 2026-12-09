module Settings
  # The handle claim, on its own form and route rather than Devise's update form, which demands
  # `current_password`: a handle is not a credential.
  class HandlesController < ApplicationController
    # The shared demo keeps its handle (Tinkerex::Demo): renaming it would rename the demo for
    # everyone until the nightly reset.
    before_action :refuse_demo!

    # Always a redirect, never a re-render: the form's one field fits in a flash.
    #
    # Assign, then `save`, rather than `update`: a blank field must clear the handle (`normalizes`
    # turns "" into nil), which the lock validation refuses while a project is published, and the
    # invalid value must still be on the object when `errors` is read.
    def update
      current_user.handle = params.require(:user).permit(:handle)[:handle]
      if current_user.save
        redirect_to return_path, notice: "Your handle is @#{current_user.handle}."
      else
        redirect_to return_path, alert: "Handle #{current_user.errors[:handle].first}."
      end
    end

    def refuse_demo!
      return unless Tinkerex::Demo.demo?(current_user)

      redirect_to return_path, alert: "The shared demo account keeps its handle."
    end

    # Where a claim returns to. The Publishing tab claims a handle inline, so it returns there. The
    # param is a project slug looked up in current_user's projects, never a path, so an unknown or
    # foreign slug falls back to the Account page and there is no open redirect.
    def return_path
      # A String or nothing: a hash param would raise TypeError in find_by, and this runs after the
      # save has already succeeded.
      slug = params[:project_id]
      slug = nil unless slug.is_a?(String) && slug.present?
      project = slug && current_user.projects.find_by(slug:)
      project ? publishing_project_path(project) : edit_user_registration_path
    end
    private :refuse_demo!, :return_path
  end
end
