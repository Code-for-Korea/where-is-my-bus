require "test_helper"

class Admin::DashboardControllerTest < ActionDispatch::IntegrationTest
  test "redirects anonymous visitors to sign in" do
    get admin_root_path

    assert_redirected_to new_session_path
  end

  test "keeps non-operators out" do
    member = User.create!(email_address: "member@example.com", password: "password123")
    sign_in_as(member)

    get admin_root_path

    assert_redirected_to root_path
  end

  test "shows counts, running trips and recent stop visits" do
    sign_in_as(users(:operator))

    get admin_root_path

    assert_response :ok
    assert_select "section", text: /운행 중인 버스/
    assert_select "td", text: buses(:one).license_plate
    assert_select "td", text: stops(:market).name
    assert_select "td", text: "정차 중"
    assert_select "turbo-frame[src='#{admin_dashboard_position_path(trips(:active_one))}'][loading='lazy']"
    assert_not_requested :any, %r{traccar.test}
  end

  test "shows the time Traccar received the position" do
    sign_in_as(users(:operator))
    stub_traccar_credentials(TraccarPositionReceipt)
    trip = trips(:active_one)
    position = { deviceId: trip.bus.traccar_device_id, serverTime: "2026-12-05T06:00:30Z", fixTime: "2026-12-05T05:56:00Z" }
    request = stub_request(:get, "#{TRACCAR_API}/api/positions?deviceId=#{trip.bus.traccar_device_id}")
      .to_return(status: 200, body: [ position ].to_json)

    get admin_dashboard_position_path(trip)

    assert_response :ok
    assert_select "turbo-frame time[datetime='2026-12-05T15:00:30+09:00']", text: "12-05 15:00:30"
    assert_requested request
  end

  test "distinguishes missing positions from a lookup failure" do
    sign_in_as(users(:operator))
    stub_traccar_credentials(TraccarPositionReceipt)
    trip = trips(:active_one)
    stub_request(:get, "#{TRACCAR_API}/api/positions?deviceId=#{trip.bus.traccar_device_id}")
      .to_return({ status: 200, body: "[]" }, { status: 500 }, { status: 200, body: '{"error":"invalid response"}' })

    get admin_dashboard_position_path(trip)
    assert_select "turbo-frame", text: "수신 기록 없음"

    get admin_dashboard_position_path(trip)
    assert_select "turbo-frame", text: "조회할 수 없음"

    get admin_dashboard_position_path(trip)
    assert_select "turbo-frame", text: "조회할 수 없음"
  end

  test "shows that the receipt is unavailable when Traccar times out" do
    sign_in_as(users(:operator))
    stub_traccar_credentials(TraccarPositionReceipt)
    trip = trips(:active_one)
    stub_request(:get, "#{TRACCAR_API}/api/positions?deviceId=#{trip.bus.traccar_device_id}").to_timeout

    get admin_dashboard_position_path(trip)

    assert_response :ok
    assert_select "turbo-frame", text: "조회할 수 없음"
  end

  test "skips Traccar when the bus is not connected or the trip has ended" do
    sign_in_as(users(:operator))
    buses(:one).update!(traccar_device_id: nil)

    get admin_dashboard_position_path(trips(:active_one))
    assert_select "turbo-frame", text: "Traccar 미연동"

    get admin_dashboard_position_path(trips(:finished_two))
    assert_select "turbo-frame", text: "운행 종료"
    assert_not_requested :any, %r{traccar.test}
  end

  test "keeps non-operators from reading the last position receipt" do
    sign_in_as(User.create!(email_address: "member@example.com", password: "password123"))

    get admin_dashboard_position_path(trips(:active_one))

    assert_redirected_to root_path
    assert_not_requested :any, %r{traccar.test}
  end
end
