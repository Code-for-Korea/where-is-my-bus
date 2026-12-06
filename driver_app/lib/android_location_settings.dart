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

  static Future<bool> open() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;

    try {
      await _channel.invokeMethod<void>('open');
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
