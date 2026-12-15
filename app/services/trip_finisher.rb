# 운전자나 운영자가 운행(Trip)을 종료한다. Traccar는 호출하지 않는다.
# 진행 중인 운행이 없어도 오류가 아니다(멱등) — 종료 응답이 유실돼 재시도하는 경우를 받아 준다.
class TripFinisher
  Result = Struct.new(:trip, keyword_init: true)

  def self.call(bus, trip_id: nil)
    trip = bus.active_trip
    return Result.new unless trip

    # 오래된 관리자 화면의 종료 요청이 다음 운행을 닫지 않게 한다.
    return Result.new if trip_id && trip.id.to_s != trip_id.to_s

    Result.new(trip: close_trip(trip))
  end

  # 운행이 끝나면 버스는 어느 정류장에도 없다. 마지막 정류장의 이탈 이벤트가 종료보다 늦게 도착하면
  # 진행 중인 운행이 없어 무시되므로(StopVisitRecorder), 열린 방문 기록은 종료 시각으로 닫아 둔다.
  def self.close_trip(trip)
    trip.with_lock do
      # 잠근 뒤 다시 읽은 상태로 확인해 이미 기록된 종료 시각을 덮어쓰지 않는다.
      next unless trip.active?

      trip.finish!
      trip.stop_visits.open.update_all(exited_at: trip.ended_at, updated_at: Time.current)
      trip
    end
  end
  private_class_method :close_trip
end
