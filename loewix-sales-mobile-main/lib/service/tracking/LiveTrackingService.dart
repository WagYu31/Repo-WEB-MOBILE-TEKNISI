import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart' hide ServiceStatus;
import 'package:workmanager/workmanager.dart';
import '../../widget/LocationAlwaysSheet.dart';
import '../api/ApiLink.dart';
import '../notification/NotificationService.dart';

class LiveTrackingService {
  static final LiveTrackingService _instance = LiveTrackingService._internal();
  factory LiveTrackingService() => _instance;
  LiveTrackingService._internal();

  static const MethodChannel _nativeChannel =
      MethodChannel('com.loewix.sales/live_tracking');

  // Jam operasional pemantauan wajib: 06:00 s/d 20:00 WIB
  static const int workStartHourWib = 6;
  static const int workEndHourWib = 20;

  String? _salesId;
  StreamSubscription<Position>? _positionSubscription;
  Timer? _heartbeatTimer;
  bool _isTracking = false;
  Position? _lastSentPosition;
  DateTime? _lastSyncTime;

  bool get isTracking => _isTracking;
  DateTime? get lastSyncTime => _lastSyncTime;
  Position? get lastSentPosition => _lastSentPosition;

  /// Cek apakah waktu saat ini berada di jam kerja 06:00 - 20:00 WIB (UTC+7)
  static bool isWithinWorkingHoursWib() {
    final wibNow = DateTime.now().toUtc().add(const Duration(hours: 7));
    return wibNow.hour >= workStartHourWib && wibNow.hour < workEndHourWib;
  }

  /// Mulai Live GPS Tracking otomatis (06:00 - 20:00 WIB & tahan swipe-close)
  Future<void> startTracking(String salesId) async {
    if (salesId.isEmpty || salesId == '0') return;
    _salesId = salesId;

    await _ensureLocationReady();

    if (Platform.isAndroid) {
      try {
        await _nativeChannel.invokeMethod('startTracking', {'salesId': salesId});
      } catch (e) {
        debugPrint('⚠️ Native sales startTracking error: $e');
      }

      // Daftarkan WorkManager 15-menit sebagai jaring pengaman tambahan
      try {
        await Workmanager()
            .initialize(salesCallbackDispatcher, isInDebugMode: false);
        await Workmanager().registerPeriodicTask(
          'salesLiveTrackingWatchdog',
          'salesLiveTrackingWatchdog',
          inputData: {'salesId': salesId},
          frequency: const Duration(minutes: 15),
          constraints: Constraints(networkType: NetworkType.connected),
          existingWorkPolicy: ExistingWorkPolicy.keep,
        );
      } catch (_) {}

      _isTracking = true;

      if (isWithinWorkingHoursWib()) {
        unawaited(_captureAndSendCurrentPosition());
      }
      _startPositionStream();
      _startHeartbeatTimer(intervalSeconds: 60);
      return;
    }

    // Fallback non-Android (iOS)
    if (_isTracking) return;
    _isTracking = true;
    if (isWithinWorkingHoursWib()) {
      await _captureAndSendCurrentPosition();
    }
    _startPositionStream();
    _startHeartbeatTimer(intervalSeconds: 25);
  }

  /// Sync ulang service native setelah izin lokasi / baterai diperbarui
  Future<void> refreshNativeServiceIfNeeded() async {
    if (!Platform.isAndroid || _salesId == null || _salesId!.isEmpty) return;
    try {
      await _nativeChannel.invokeMethod('startTracking', {'salesId': _salesId});
    } catch (_) {}
  }

  /// Hentikan tracking (dipanggil saat Logout)
  Future<void> stopTracking() async {
    _isTracking = false;
    _salesId = null;
    await _positionSubscription?.cancel();
    _positionSubscription = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    if (Platform.isAndroid) {
      try {
        await _nativeChannel.invokeMethod('stopTracking');
      } catch (_) {}
      try {
        await Workmanager().cancelByUniqueName('salesLiveTrackingWatchdog');
      } catch (_) {}
    }
  }

  Future<bool> isGpsServiceEnabled() async {
    try {
      if (Platform.isAndroid) {
        final nativeRes =
            await _nativeChannel.invokeMethod<bool>('isLocationEnabled');
        if (nativeRes != null) return nativeRes;
      }
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return false;
    }
  }

  Future<bool> isLocationAlwaysGranted() async {
    try {
      final status = await Permission.locationAlways.status;
      return status.isGranted;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      final res = await _nativeChannel
          .invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res ?? false;
    } catch (_) {
      try {
        return await Permission.ignoreBatteryOptimizations.isGranted;
      } catch (_) {
        return true;
      }
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      await _nativeChannel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {
      try {
        await Permission.ignoreBatteryOptimizations.request();
      } catch (_) {}
    }
    return await isIgnoringBatteryOptimizations();
  }

  Future<bool> requestLocationAlways() async {
    try {
      final opened = await openAppSettings();
      if (!opened) {
        await Geolocator.openAppSettings();
      }
      return await isLocationAlwaysGranted();
    } catch (_) {
      return false;
    }
  }

  Future<bool> promptLocationAlways(BuildContext context) async {
    return await LocationAlwaysSheet.show(context);
  }

  Future<void> _ensureLocationReady() async {
    try {
      PermissionStatus permission = await Permission.location.status;
      if (permission.isDenied) {
        permission = await Permission.location.request();
      }
      if (permission.isGranted) {
        final alwaysStatus = await Permission.locationAlways.status;
        if (!alwaysStatus.isGranted) {
          await Permission.locationAlways.request();
        }
      }
    } catch (e) {
      debugPrint('⚠️ Sales LiveTracking ready check error: $e');
    }
  }

  void _startPositionStream() {
    _positionSubscription?.cancel();

    const locationSettings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 20,
    );

    _positionSubscription = Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen(
      (Position position) {
        if (isWithinWorkingHoursWib()) {
          _sendPositionToServer(position);
        }
      },
      onError: (error) {
        debugPrint('⚠️ Sales LiveTracking stream error: $error');
      },
    );
  }

  void _startHeartbeatTimer({int intervalSeconds = 25}) {
    _heartbeatTimer?.cancel();
    _heartbeatTimer =
        Timer.periodic(Duration(seconds: intervalSeconds), (_) async {
      if (!_isTracking || !isWithinWorkingHoursWib()) return;
      await _captureAndSendCurrentPosition();
    });
  }

  Future<void> _captureAndSendCurrentPosition() async {
    if (!isWithinWorkingHoursWib()) return;
    try {
      final gpsEnabled = await Geolocator.isLocationServiceEnabled();
      if (!gpsEnabled) {
        await _sendGpsDisabledPing();
        return;
      }

      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 8),
        );
      } catch (_) {
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown != null) {
          final ageSec =
              DateTime.now().difference(lastKnown.timestamp).inSeconds;
          if (ageSec <= 120 &&
              lastKnown.accuracy > 0 &&
              lastKnown.accuracy <= 80.0) {
            position = lastKnown;
          }
        }
      }
      if (position != null) {
        await _sendPositionToServer(position);
      }
    } catch (e) {
      debugPrint('⚠️ Sales LiveTracking capture error: $e');
    }
  }

  Future<void> _sendGpsDisabledPing() async {
    if (_salesId == null || _salesId!.isEmpty) return;
    try {
      await http
          .post(
            Uri.parse(Api.SalesTrackingUrl),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'sales_id': _salesId,
              'gps_disabled': 1,
            }),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  Future<void> _sendPositionToServer(Position position) async {
    if (_salesId == null || _salesId!.isEmpty || !isWithinWorkingHoursWib()) {
      return;
    }

    if (position.latitude.isNaN || position.longitude.isNaN) return;
    if (position.latitude.abs() < 0.00001 &&
        position.longitude.abs() < 0.00001) {
      return;
    }
    if (position.accuracy <= 0 ||
        position.accuracy > (_lastSentPosition != null ? 150.0 : 250.0)) {
      return;
    }

    if (_lastSentPosition != null) {
      final prev = _lastSentPosition!;
      final distance = Geolocator.distanceBetween(
        prev.latitude,
        prev.longitude,
        position.latitude,
        position.longitude,
      );
      final elapsedSec = DateTime.now().difference(prev.timestamp).inSeconds;

      if (distance > 500 && elapsedSec > 0 && elapsedSec <= 120) {
        final impliedKmh = (distance / elapsedSec) * 3.6;
        final snappingFromCoarse =
            prev.accuracy > 100 && position.accuracy <= 30;
        if (impliedKmh > 180 && !snappingFromCoarse) return;
      }

      if (position.accuracy > 65 &&
          prev.accuracy <= 25 &&
          elapsedSec <= 180 &&
          distance <= position.accuracy * 1.5) {
        return;
      }

      final speedKmh = position.speed * 3.6;
      final deadbandM = math.max(10.0, math.min(25.0, position.accuracy * 0.5));
      if (speedKmh < 3.0 && distance < deadbandM && elapsedSec < 45) return;

      if (distance < 8 && elapsedSec < 18) return;
    }

    _lastSentPosition = position;

    try {
      final payload = {
        'sales_id': _salesId,
        'latitude': position.latitude.toString(),
        'longitude': position.longitude.toString(),
        'accuracy': position.accuracy.toStringAsFixed(1),
        'speed': (position.speed * 3.6).toStringAsFixed(1),
        'heading': position.heading.toStringAsFixed(1),
        'is_mock': position.isMocked ? 1 : 0,
        'gps_disabled': 0,
      };

      final res = await http
          .post(
            Uri.parse(Api.SalesTrackingUrl),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        _lastSyncTime = DateTime.now();
      }
    } catch (e) {
      debugPrint('⚠️ Sales LiveTracking send error: $e');
    }
  }
}
