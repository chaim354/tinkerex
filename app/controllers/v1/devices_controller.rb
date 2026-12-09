module V1
  class DevicesController < BaseController
    # The gate this controller deliberately lacks, the demo refusal and the 503 rule are
    # V1::DeviceEnrolment's, shared with the login door (V1::Devices::LoginsController#create).
    include V1::DeviceEnrolment

    # POST /v1/devices { name } -> register an additional device for the current user, with the
    # same two extra fields, in the same order.
    def create
      return render(json: DEMO_REFUSAL, status: :forbidden) if Tinkerex::Demo.demo?(current_user)

      name = params[:name].presence || "device"
      sync = sync_grant_for(current_user, name)
      device = Device.register!(user: current_user, name:, sync_device_id: sync&.fetch(:device_id))
      render json: { device_id: device.id, device_token: device.plaintext_token, library: library_info, sync: },
             status: :created
    end
  end
end
