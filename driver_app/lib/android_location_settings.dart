import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AndroidLocationSettings {
  static const _channel = MethodChannel('driver_app/location_settings');

  static Future<bool> needsBackgroundPermission() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;

    try {
      return await _channel.invokeMethod<bool>('needsBackgroundPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> open() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;

    try {
      await _channel.invokeMethod<void>('open');
    } on MissingPluginException {
      return;
    } on PlatformException {
      // 스낵바의 안내에 따라 설정을 직접 열 수 있다.
      return;
    }
  }
}
