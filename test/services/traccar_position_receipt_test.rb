require "test_helper"
require "socket"
require "timeout"

class TraccarPositionReceiptTest < ActiveSupport::TestCase
  test "returns unavailable before the default HTTP timeout when Traccar accepts a connection but never replies" do
    TCPServer.open("127.0.0.1", 0) do |server|
      TraccarPositionReceipt.stub_credentials(base_url: "http://127.0.0.1:#{server.addr[1]}", token: "test-token")

      deadline = Class.new(StandardError)
      receipt = Timeout.timeout(5, deadline) { TraccarPositionReceipt.call(1) }

      assert_equal :unavailable, receipt.status
    end
  ensure
    TraccarPositionReceipt.clear_stubbed_credentials
  end
end
