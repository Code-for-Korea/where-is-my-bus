require "test_helper"

class Admin::NavigationTest < ActionDispatch::IntegrationTest
  setup { sign_in_as(users(:operator)) }

  test "marks only the current menu on each section's landing page" do
    [
      admin_root_path,
      admin_regions_path,
      admin_routes_path,
      admin_stops_path,
      admin_buses_path,
      admin_bus_registration_guide_path
    ].each do |path|
      get path

      assert_response :success
      assert_select "aside nav a[aria-current]", count: 1 do
        assert_select "[href=?][aria-current=page]", path
      end
    end
  end

  test "keeps the stops menu current on detail and edit pages" do
    stop = stops(:hospital)

    [ admin_stop_path(stop), edit_admin_stop_path(stop) ].each do |path|
      get path

      assert_response :success
      assert_select "aside nav a[aria-current]", count: 1 do
        assert_select "[href=?][aria-current=true]", admin_stops_path
      end
    end
  end
end
