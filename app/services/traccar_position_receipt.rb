class TraccarPositionReceipt
  include TraccarApiClient

  Receipt = Struct.new(:status, :received_at, keyword_init: true)

  def self.call(device_id)
    return Receipt.new(status: :unlinked) unless device_id

    response = request(:get, "/api/positions?deviceId=#{device_id}", open_timeout: 1, read_timeout: 1, max_retries: 0)
    positions = JSON.parse(response.body)
    return Receipt.new(status: :unavailable) unless positions.is_a?(Array)
    return Receipt.new(status: :none) if positions.empty?

    position = positions.first
    unless position.is_a?(Hash) && position["deviceId"] == device_id && position["serverTime"].is_a?(String)
      return Receipt.new(status: :unavailable)
    end

    Receipt.new(status: :received, received_at: Time.iso8601(position["serverTime"]))
  rescue *RESCUED_ERRORS, ArgumentError, SystemCallError, IOError, Net::HTTPBadResponse
    Receipt.new(status: :unavailable)
  end
end
