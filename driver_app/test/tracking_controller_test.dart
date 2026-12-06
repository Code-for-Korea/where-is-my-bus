import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:traccar_client_sdk/traccar_client_sdk.dart';
import 'package:whereismybusapp/api_client.dart';
import 'package:whereismybusapp/driver_registration.dart';
import 'package:whereismybusapp/l10n/app_strings.dart';
import 'package:whereismybusapp/l10n/language_settings.dart';
import 'package:whereismybusapp/tracking_controller.dart';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

const _trip = {
  'id': 7,
  'routeId': 1,
  'routeName': '1번 노선',
  'startedAt': '2026-10-24T09:00:00+09:00',
  'position': {'previous': null, 'current': null, 'next': '고성터미널'},
};

/// 위치 전송 SDK 대역 — 호출 순서를 기록하고, 필요하면 시작 실패(권한 거부)를 흉내낸다.
/// 네이티브 쪽 상태도 흉내낸다: [tracking]은 실제 전송 여부(isTracking), [stale]이면 start()가 예외 없이
/// 성공해도 전송이 켜지지 않다가 init()을 다시 불러야 살아난다(백그라운드에서 네이티브 상태가 어긋난 경우),
/// [neverStarts]면 init을 해도 전송이 켜지지 않는다.
class _FakeSdk extends TraccarClientSdk {
  final calls = <String>[];
  bool failStart = false;
  bool tracking = false;
  bool stale = false;
  bool neverStarts = false;
  Future<void> Function()? onStart; // start() 도중에 다른 일이 끼어드는 상황을 만든다

  @override
  Future<void> init(Config config) async {
    calls.add('init');
    stale = false;
  }

  @override
  Future<void> setConfig(Config config) async => calls.add('setConfig');

  @override
  Future<void> start() async {
    calls.add('start');
    await onStart?.call();
    if (failStart) throw Exception('permission denied');
    if (!stale && !neverStarts) tracking = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    tracking = false;
  }

  @override
  Future<bool> isTracking() async => tracking;

  @override
  Future<List<LogEntry>> getLogs() async => const [];
}

/// 서버 대역 — 경로별 응답을 바꿀 수 있고 요청을 기록한다.
class _Server {
  http.Response Function() start = () => _json({'trip': _trip});
  http.Response Function() end = () => _json({'ended': true});
  Future<http.Response> Function() bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': null});
  final requests = <String>[];

  int count(String path) => requests.where((r) => r.endsWith(path)).length;

  MockClient get client => MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        switch (request.url.path) {
          case '/integrations/traccar/trips/start':
            return start();
          case '/integrations/traccar/trips/end':
            return end();
          case '/integrations/traccar/bus':
            return bus();
        }
        return http.Response('', 404);
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeSdk sdk;
  late _Server server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'admin_url': 'localhost:3000',
      'device_id': 'dev1',
      'traccar_server_url': 'http://localhost:5055',
      'bus_number': '1',
      'route_name': '1번 노선',
    });
    await DriverRegistration.load();
    TrackingController.resetForTest();
    sdk = _FakeSdk();
    server = _Server();
    TrackingController.sdk = sdk;
    TrackingController.verifyDelay = Duration.zero;
    ApiClient.client = server.client;
  });

  tearDown(TrackingController.resetForTest);

  group('운행 시작', () {
    test('Android 백그라운드 위치 권한 안내를 서버 종료 응답보다 먼저 표시한다', () async {
      const channel = MethodChannel('driver_app/location_settings');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'needsBackgroundPermission');
        return true;
      });
      sdk.failStart = true;
      bool? helpWhenEnding;
      server.end = () {
        helpWhenEnding = TrackingController.showBackgroundLocationHelp.value;
        return _json({'ended': true});
      };

      await TrackingController.toggle();

      expect(helpWhenEnding, isTrue);
      expect(server.count('/integrations/traccar/trips/end'), 1);
      expect(TrackingController.isTracking.value, isFalse);
      expect(TrackingController.showBackgroundLocationHelp.value, isTrue);
      expect(TrackingController.lastError.value, isNull);
    });

    test('서버에 운행을 시작한 뒤에야 위치 전송을 켠다', () async {
      await TrackingController.toggle();

      expect(server.requests, ['POST /integrations/traccar/trips/start']);
      expect(sdk.calls, ['init', 'setConfig', 'start']);
      expect(TrackingController.isTracking.value, isTrue);
      expect(TrackingController.position.value!.next, '고성터미널');
      expect(TrackingController.lastError.value, isNull);
      expect(TrackingController.logs.value.single.started, isTrue);
    });

    test('노선이 배정되지 않았으면(422) 위치 전송을 켜지 않고 안내한다', () async {
      server.start = () => _json({'error': 'no_route_assigned'}, 422);

      await TrackingController.toggle();

      expect(TrackingController.lastError.value, AppStrings.noRouteAssignedError);
      expect(TrackingController.isTracking.value, isFalse);
      expect(sdk.calls, isEmpty);
    });

    test('서버에 닿지 못하면 위치 전송을 켜지 않는다', () async {
      ApiClient.client = MockClient((_) async => throw const SocketException('down'));

      await TrackingController.toggle();

      expect(TrackingController.lastError.value, AppStrings.serverUnreachableError);
      expect(TrackingController.isTracking.value, isFalse);
      expect(sdk.calls, isEmpty);
    });

    test('위치 권한이 거부되면 서버에 열린 운행을 되돌리고 안내한다', () async {
      sdk.failStart = true;

      await TrackingController.toggle();

      expect(TrackingController.lastError.value, AppStrings.startFailedPermission);
      expect(TrackingController.isTracking.value, isFalse);
      expect(server.count('/trips/start'), 1);
      expect(server.count('/trips/end'), 1);
    });
  });

  group('운행을 끝낸 뒤 같은 프로세스에서 다시 시작 (백그라운드 대기 뒤)', () {
    setUp(() async {
      await TrackingController.toggle(); // 운행 시작
      await TrackingController.toggle(); // 운행 종료 — 앱은 백그라운드로 남는다
      server.requests.clear();
      sdk.calls.clear();
    });

    test('네이티브 상태가 어긋나 있어도 시작할 때 처음부터 다시 초기화해서 전송이 켜진다', () async {
      sdk.stale = true; // 이때 start()만 부르면 예외 없이 끝나지만 전송은 안 켜진다

      await TrackingController.toggle();

      expect(sdk.calls, ['init', 'setConfig', 'start']);
      expect(sdk.tracking, isTrue);
      expect(TrackingController.isTracking.value, isTrue);
      expect(TrackingController.lastError.value, isNull);
    });

    test('init 뒤에도 전송이 안 켜지면 한 번 더 시도하고, 그래도 안 되면 운행은 유지한 채 경고한다', () async {
      sdk.neverStarts = true;

      await TrackingController.toggle();

      expect(sdk.calls, ['init', 'setConfig', 'start', 'stop', 'init', 'setConfig', 'start']);
      expect(TrackingController.lastError.value, AppStrings.locationUnstable);
      expect(TrackingController.isTracking.value, isTrue);
      expect(server.count('/trips/end'), 0); // 오판으로 정상 운행을 서버에서 끊지 않는다
    });

    test('이미 전송 중이면 start()를 또 부르지 않는다', () async {
      sdk.tracking = true;

      await TrackingController.toggle();

      expect(sdk.calls, ['init', 'setConfig']);
      expect(TrackingController.isTracking.value, isTrue);
      expect(TrackingController.lastError.value, isNull);
    });
  });

  group('앞으로 돌아왔을 때 전송 복구', () {
    setUp(() async {
      server.bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': _trip});
      await TrackingController.toggle(); // 운행 중
      sdk.calls.clear();
    });

    test('운행 중인데 네이티브 전송이 꺼져 있으면 다시 켠다', () async {
      sdk.tracking = false; // 백그라운드에서 OS가 서비스를 정리

      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(sdk.calls, ['init', 'setConfig', 'start']);
      expect(sdk.tracking, isTrue);
    });

    test('전송이 살아 있으면 아무것도 하지 않는다', () async {
      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(sdk.calls, isEmpty);
    });

    test('복구가 실패하면 운전자에게 오류를 보여 준다', () async {
      sdk.tracking = false;
      sdk.failStart = true;

      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(TrackingController.lastError.value, AppStrings.startFailedPermission);
      expect(TrackingController.isTracking.value, isTrue); // 운행 상태는 서버가 정한다
    });

    test('복구 도중 도착한 옛 서버 조회는 폐기되고, 복구 뒤 조회가 서버 종료를 반영한다', () async {
      sdk.tracking = false;
      final gates = [Completer<void>(), Completer<void>()];
      var calls = 0;
      server.bus = () async {
        await gates[calls++].future;
        return _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': null});
      };

      // 복귀 직전에 이미 출발한 조회(첫 번째)가 복구 중에 도착하는 상황
      final early = TrackingController.syncWithServer();
      sdk.onStart = () async {
        gates[0].complete();
        await early;
      };
      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(sdk.tracking, isTrue); // 옛 조회가 복구 중인 전송을 끄지 않았다
      expect(TrackingController.lastError.value, isNull);
      expect(sdk.calls, isNot(contains('stop'))); // 복구 중에는 끄지 않았다

      gates[1].complete(); // 복구 뒤 출발한 조회(두 번째)는 서버 종료를 반영한다
      await pumpEventQueue();
      expect(sdk.tracking, isFalse);
      expect(TrackingController.isTracking.value, isFalse);
      expect(TrackingController.lastError.value, AppStrings.tripEndedByServer);
    });

    test('복구 확인 중 운전자가 운행을 종료하면 전송을 다시 켜지 않는다', () async {
      sdk.tracking = false;
      var startedByRecover = false;
      sdk.onStart = () async => startedByRecover = true;
      final recover = TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);
      await TrackingController.toggle(); // 종료
      await recover;

      expect(startedByRecover, isFalse);
      expect(sdk.tracking, isFalse);
    });

    test('전송이 살아 있어도 서버 운행이 이미 끝났다면 복귀 직후 정리한다', () async {
      server.bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': null});

      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);
      await pumpEventQueue();

      expect(sdk.calls, contains('stop'));
      expect(TrackingController.lastError.value, AppStrings.tripEndedByServer);
    });

    test('운행 중이 아니면 건드리지 않는다', () async {
      await TrackingController.toggle(); // 종료
      server.bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': null});
      sdk.calls.clear();

      await TrackingController.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(sdk.calls, isEmpty);
    });
  });

  group('운행 종료', () {
    setUp(() async {
      await TrackingController.toggle(); // 운행 시작
      server.requests.clear();
      sdk.calls.clear();
    });

    test('서버에 운행을 종료한 뒤에 위치 전송을 멈춘다', () async {
      await TrackingController.toggle();

      expect(server.requests, ['POST /integrations/traccar/trips/end']);
      expect(sdk.calls, ['stop']);
      expect(TrackingController.isTracking.value, isFalse);
      expect(TrackingController.position.value, isNull);
      expect(TrackingController.logs.value.first.started, isFalse);
    });

    test('서버가 종료를 확인하지 못하면 운행 중 상태를 유지하고 다시 누르면 재시도한다', () async {
      server.end = () => http.Response('boom', 503);

      await TrackingController.toggle();

      expect(TrackingController.lastError.value, AppStrings.endFailedError(503));
      expect(TrackingController.isTracking.value, isTrue);
      expect(sdk.calls, isEmpty);

      server.end = () => _json({'ended': true});
      await TrackingController.toggle();

      expect(TrackingController.isTracking.value, isFalse);
      expect(sdk.calls, ['stop']);
    });
  });

  group('서버와 맞추기 (앱을 다시 켰을 때 등)', () {
    test('재개 실패 안내는 언어를 바꾼 뒤 정상 재개하면 사라진다', () async {
      await LanguageSettings.setLanguage(AppLanguage.ko);
      addTearDown(() => LanguageSettings.setLanguage(null));
      const channel = MethodChannel('driver_app/location_settings');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'needsBackgroundPermission');
        return true;
      });
      server.bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': _trip});
      sdk.failStart = true;

      await TrackingController.syncWithServer();
      expect(TrackingController.showBackgroundLocationHelp.value, isTrue);
      await TrackingController.syncWithServer();
      expect(TrackingController.showBackgroundLocationHelp.value, isTrue);
      expect(server.count('/trips/end'), 0);

      await LanguageSettings.setLanguage(AppLanguage.en);
      sdk.failStart = false;
      await TrackingController.syncWithServer();

      expect(TrackingController.isTracking.value, isTrue);
      expect(TrackingController.showBackgroundLocationHelp.value, isFalse);
      expect(TrackingController.lastError.value, isNull);
    });

    test('재등록을 시작한 뒤에는 이전 차량의 위치 권한 안내가 도착해도 무시한다', () async {
      const channel = MethodChannel('driver_app/location_settings');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final checkingPermission = Completer<void>();
      final permissionResult = Completer<bool>();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (_) {
        checkingPermission.complete();
        return permissionResult.future;
      });
      server.bus = () async => _json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': _trip});
      sdk.failStart = true;

      final sync = TrackingController.syncWithServer();
      await checkingPermission.future;
      await TrackingController.forceStop();
      permissionResult.complete(true);
      await sync;

      expect(TrackingController.showBackgroundLocationHelp.value, isFalse);
    });

    test('서버에 열린 운행이 있으면 위치 전송을 자동으로 재개한다', () async {
      server.bus = () async => _json({
            'busNumber': '1',
            'route': {'name': '1번 노선'},
            'activeTrip': {..._trip, 'position': {'previous': '고성터미널', 'current': '고성시장', 'next': '고성병원'}},
          });

      await TrackingController.syncWithServer();

      expect(sdk.calls, ['init', 'setConfig', 'start']);
      expect(TrackingController.isTracking.value, isTrue);
      expect(TrackingController.position.value!.current, '고성시장');
      expect(server.count('/trips/start'), 0); // 새 운행을 만들지 않는다
    });

    test('서버 쪽 운행이 이미 끝났으면 위치 전송을 멈추고 알린다', () async {
      await TrackingController.toggle();
      sdk.calls.clear();

      await TrackingController.syncWithServer(); // 기본 응답: 열린 운행 없음

      expect(sdk.calls, ['stop']);
      expect(TrackingController.isTracking.value, isFalse);
      expect(TrackingController.lastError.value, AppStrings.tripEndedByServer);
    });

    test('열린 운행이 없고 운행 중도 아니면 아무 일도 하지 않는다', () async {
      await TrackingController.syncWithServer();

      expect(sdk.calls, isEmpty);
      expect(TrackingController.isTracking.value, isFalse);
      expect(TrackingController.lastError.value, isNull);
    });

    test('서버에 닿지 못하면 현재 상태를 그대로 둔다', () async {
      await TrackingController.toggle();
      sdk.calls.clear();
      ApiClient.client = MockClient((_) async => throw const SocketException('down'));

      await TrackingController.syncWithServer();

      expect(TrackingController.isTracking.value, isTrue);
      expect(sdk.calls, isEmpty);
    });

    test('관리자가 노선을 바꾸면 차량 번호·노선 이름이 갱신된다', () async {
      server.bus = () async => _json({'busNumber': '2', 'route': {'name': '2번 노선'}, 'activeTrip': null});

      await TrackingController.syncWithServer();

      expect(DriverRegistration.busNumber, '2');
      expect(DriverRegistration.routeName, '2번 노선');
    });

    test('노선 배정이 풀리면 노선 이름이 비워진다', () async {
      server.bus = () async => _json({'busNumber': '1', 'route': null, 'activeTrip': null});

      await TrackingController.syncWithServer();

      expect(DriverRegistration.routeName, isNull);
    });

    test('운행을 종료하는 사이 늦게 도착한 옛 조회 결과로 위치 전송을 다시 켜지 않는다', () async {
      await TrackingController.toggle(); // 운행 중
      final gate = Completer<http.Response>();
      server.bus = () => gate.future;

      final sync = TrackingController.syncWithServer(); // 조회가 아직 서버 응답을 기다리는 중
      await Future<void>.delayed(Duration.zero);
      await TrackingController.toggle(); // 그 사이 운전자가 운행 종료
      sdk.calls.clear();

      gate.complete(_json({'busNumber': '1', 'route': {'name': '1번 노선'}, 'activeTrip': _trip})); // 종료 전 상태
      await sync;

      expect(TrackingController.isTracking.value, isFalse);
      expect(sdk.calls, isEmpty);
    });
  });

  group('재등록 전 강제 정지', () {
    test('운행 중이면 서버 운행을 종료해 보고 위치 전송을 멈춘다', () async {
      await TrackingController.toggle();
      server.requests.clear();
      sdk.calls.clear();

      await TrackingController.forceStop();

      expect(server.count('/trips/end'), 1);
      expect(sdk.calls, ['stop']);
      expect(TrackingController.isTracking.value, isFalse);
    });

    test('서버 종료가 실패해도 재등록은 막지 않는다', () async {
      await TrackingController.toggle();
      server.end = () => http.Response('boom', 500);
      sdk.calls.clear();

      await TrackingController.forceStop();

      expect(sdk.calls, ['stop']);
      expect(TrackingController.isTracking.value, isFalse);
    });

    test('운행 중이 아니면 서버를 부르지 않는다', () async {
      await TrackingController.forceStop();

      expect(server.requests, isEmpty);
      expect(sdk.calls, isEmpty);
    });
  });
}
