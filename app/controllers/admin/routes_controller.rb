module Admin
  class RoutesController < BaseController
    before_action :set_route, only: %i[show edit update destroy sync_group]

    def index
      @routes = Route.ordered.includes(:route_stops)
      @regions_by_route = Route.regions_by_route(@routes)
    end

    def show
      @route_stops = @route.route_stops.includes(:stop)
      @regions = @route.regions.includes(Route::PRELOAD_ANCESTORS)
      @candidate_stops = Stop.where.not(id: @route.stop_ids).ordered
      @next_sequence = (@route_stops.map(&:sequence).max || 0) + 1
      @buses = @route.buses.ordered.includes(:active_trip)
      @candidate_buses = Bus.where.not(route_id: @route.id).or(Bus.where(route_id: nil)).ordered.includes(:route)
    end

    def new
      @route = Route.new
    end

    def create
      result = RouteRegistration.create(route_params)
      return redirect_to admin_route_path(result.record), notice: "노선이 등록되었습니다." if result.success?

      @route = result.record
      render_failure :new, result
    end

    def edit
    end

    def update
      result = RouteRegistration.update(@route, route_params)
      return redirect_to admin_route_path(@route), notice: "노선이 수정되었습니다." if result.success?

      render_failure :edit, result
    end

    def destroy
      result = RouteRegistration.destroy(@route)
      if result.success?
        redirect_to admin_routes_path, notice: "노선이 삭제되었습니다.", status: :see_other
      else
        redirect_to admin_route_path(@route), alert: "삭제할 수 없습니다: #{result.error}", status: :see_other
      end
    end

    # Traccar 그룹을 Rails 값으로 다시 맞춘다.
    # 자원이 삭제됐으면 docs/deployment.md "Rails와 Traccar의 자원이 어긋날 때"를 따른다.
    def sync_group
      result = RouteRegistration.update(@route, {})
      if result.success?
        redirect_to admin_route_path(@route), notice: "Traccar 노선 동기화에 성공했습니다."
      else
        redirect_to admin_route_path(@route), alert: result.error
      end
    end

    private

    def set_route
      @route = Route.find(params[:id])
    end

    def route_params
      params.require(:route).permit(:name)
    end
  end
end
