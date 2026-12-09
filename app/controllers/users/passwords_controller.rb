module Users
  class PasswordsController < Devise::PasswordsController
    # Each POST sends a real email, so an unthrottled endpoint is a mail cannon aimed at any address,
    # and a fast way to get the sending domain listed as spam.
    rate_limit to: 5, within: 15.minutes, only: :create,
               with: -> {
                 redirect_to new_user_password_path,
                             alert: "Too many reset requests. Try again later."
               }

    # The shared demo account's password is nobody's to reset, and asking must not reveal which
    # address is the demo. So the demo address takes exactly the path of an address with no account
    # (the unsaved `:not_found` record Devise builds for a miss), which paranoid mode answers like
    # every other address: nothing sent, no token minted (demo_guards_test.rb).
    def create
      return super unless Tinkerex::Demo.demo_email?(resource_params[:email])

      self.resource = resource_class.new(email: resource_params[:email])
      resource.errors.add(:email, :not_found)
      if successfully_sent?(resource)
        respond_with({}, location: after_sending_reset_password_instructions_path_for(resource_name))
      else
        respond_with(resource)
      end
    end
  end
end
