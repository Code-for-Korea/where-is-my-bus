class TraccarPositionReceipt
  include TraccarApiClient

  Receipt = Struct.new(:status, :received_at, keyword_init: true)

  def self.call(device_id)
    return Receipt.new(status: :unlinked) unless device_id

    response = request(:get, "/api/positions?deviceId=#{device_id}", timeout: 1)
    case JSON.parse(response.body, symbolize_names: true)
    in []
      Receipt.new(status: :none)
    in [ { serverTime: String => timestamp } ]
      Receipt.new(status: :received, received_at: Time.iso8601(timestamp))
    else
      Receipt.new(status: :unavailable)
    end
  rescue *RESCUED_ERRORS, ArgumentError, SystemCallError, IOError, Net::HTTPBadResponse
    Receipt.new(status: :unavailable)
  end
end
