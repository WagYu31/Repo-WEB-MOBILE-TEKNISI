import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_theme.dart';
import '../../service/model/SalesModel.dart';
import '../../service/provider/SalesProvider.dart';
import 'TaskDetailPage.dart';

class _NavStep {
  final String instruction;
  final String roadName;
  final String maneuverType;
  final String modifier;
  final double distanceMeters;
  final LatLng location;

  const _NavStep({
    required this.instruction,
    required this.roadName,
    required this.maneuverType,
    required this.modifier,
    required this.distanceMeters,
    required this.location,
  });
}

class VisitLiveMapPage extends StatefulWidget {
  final VisitTask task;
  const VisitLiveMapPage({super.key, required this.task});

  @override
  State<VisitLiveMapPage> createState() => _VisitLiveMapPageState();
}

class _VisitLiveMapPageState extends State<VisitLiveMapPage>
    with TickerProviderStateMixin {
  static const _ctrlChannel = MethodChannel('com.loewix.sales/live_tracking');
  static const _compassChannel = EventChannel('com.loewix.sales/compass');

  late VisitTask _task;
  final MapController _mapController = MapController();

  // GPS & smooth interpolated display position
  LatLng? _rawUserLatLng;
  LatLng? _displayUserLatLng;
  LatLng? _glideFromLatLng;
  LatLng? _glideToLatLng;
  LatLng? _customerLatLng;

  double _speedKmh = 0.0;
  bool _isSatellite = false;
  bool _isLoadingRoute = false;
  bool _isGeocoding = false;
  bool _mapReady = false;
  bool _initialFitDone = false;

  // Navigation & Follow Mode
  bool _isNavigating = false;
  bool _autoFollow = false;
  bool _headingUpMap = false;

  // Live Compass & Map Camera Rotation (60fps ValueNotifiers)
  final ValueNotifier<double> _headingNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _mapRotationNotifier = ValueNotifier<double>(0.0);
  double _compassDeg = 0.0;
  bool _hasCompassSensor = false;
  DateTime _lastMapRotateAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _lastAppliedMapRot = 0.0;

  // OSRM real road route & turn-by-turn steps
  List<LatLng> _fullRoadPoints = [];
  List<LatLng> _activeRoadPoints = [];
  List<_NavStep> _navSteps = [];
  int _activeStepIdx = 0;
  double? _roadDistanceMeters;
  int? _roadDurationSeconds;
  LatLng? _lastRoutedUser;
  DateTime _lastRerouteAt = DateTime.fromMillisecondsSinceEpoch(0);

  StreamSubscription<Position>? _posSub;
  StreamSubscription<dynamic>? _compassSub;
  StreamSubscription<MapEvent>? _mapEventSub;
  late final AnimationController _pulseCtrl;
  late final AnimationController _glideCtrl;

  @override
  void initState() {
    super.initState();
    _task = widget.task;

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat();

    _glideCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    )..addListener(_onGlideTick);

    _mapEventSub = _mapController.mapEventStream.listen(_onMapEvent);

    _startCompassStream();
    _initLocations();
  }

  @override
  void dispose() {
    _setKeepScreenOn(false);
    _posSub?.cancel();
    _compassSub?.cancel();
    _mapEventSub?.cancel();
    _pulseCtrl.dispose();
    _glideCtrl.dispose();
    _headingNotifier.dispose();
    _mapRotationNotifier.dispose();
    super.dispose();
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    try {
      await _ctrlChannel.invokeMethod('setKeepScreenOn', {'enabled': enabled});
    } catch (_) {}
  }

  // ── Native Hardware Compass Stream (0°=North, 90°=East, 180°=South, 270°=West) ──
  void _startCompassStream() {
    try {
      _compassSub = _compassChannel.receiveBroadcastStream().listen((event) {
        if (!mounted || event == null) return;
        final deg = (event as num).toDouble();
        _hasCompassSensor = true;
        _compassDeg = deg;

        // Saat melaju cepat (>12 km/j), GPS course lebih akurat dari kompas magnetik
        // Saat diam atau jalan pelan (<12 km/j), langsung ikut arah hadap HP secara real-time!
        if (_speedKmh < 12.0) {
          _updateHeadingSmooth(deg);
          if (_isNavigating && _autoFollow && _headingUpMap && _mapReady) {
            _applyHeadingUpCameraRotation(deg);
          }
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  void _updateHeadingSmooth(double targetDeg) {
    final normTarget = ((targetDeg % 360.0) + 360.0) % 360.0;
    final current = _headingNotifier.value;
    final curNorm = ((current % 360.0) + 360.0) % 360.0;
    var delta = normTarget - curNorm;
    if (delta > 180.0) delta -= 360.0;
    if (delta < -180.0) delta += 360.0;
    // Hindari micro-jitter < 0.6 derajat
    if (delta.abs() < 0.6) return;
    _headingNotifier.value = current + delta;
  }

  void _applyHeadingUpCameraRotation(double headingDeg) {
    final now = DateTime.now();
    if (now.difference(_lastMapRotateAt).inMilliseconds < 80) return;

    final targetRot = -(((headingDeg % 360.0) + 360.0) % 360.0);
    var diff = targetRot - _lastAppliedMapRot;
    while (diff > 180.0) {
      diff -= 360.0;
    }
    while (diff < -180.0) {
      diff += 360.0;
    }
    if (diff.abs() < 2.2) return;

    _lastAppliedMapRot = (_lastAppliedMapRot + diff * 0.45);
    _lastMapRotateAt = now;
    try {
      _mapController.rotate(_lastAppliedMapRot);
      _mapRotationNotifier.value = _lastAppliedMapRot;
    } catch (_) {}
  }

  void _onMapEvent(MapEvent event) {
    if (!mounted) return;
    // Sync camera rotation so 3D motor & labels always stay mathematically aligned
    final camRot = event.camera.rotation;
    if ((_mapRotationNotifier.value - camRot).abs() > 0.25) {
      _mapRotationNotifier.value = camRot;
    }

    // Jika user menggeser peta secara manual saat mode ikuti aktif, jeda auto-follow dengan sopan
    if (event is MapEventMoveStart &&
        event.source != MapEventSource.mapController &&
        _autoFollow) {
      setState(() => _autoFollow = false);
    }
  }

  // ── Smooth 60 FPS Motor Gliding Interpolation ───────────
  void _onGlideTick() {
    if (!mounted || _glideFromLatLng == null || _glideToLatLng == null) return;
    final t = Curves.easeOutCubic.transform(_glideCtrl.value);
    final lat = _glideFromLatLng!.latitude +
        (_glideToLatLng!.latitude - _glideFromLatLng!.latitude) * t;
    final lon = _glideFromLatLng!.longitude +
        (_glideToLatLng!.longitude - _glideFromLatLng!.longitude) * t;
    final next = LatLng(lat, lon);

    setState(() {
      _displayUserLatLng = next;
      if (_activeRoadPoints.length >= 2) {
        _activeRoadPoints[0] = next;
      }
    });

    if (_autoFollow && _mapReady) {
      _moveCameraToFollow(next);
    }
  }

  void _moveCameraToFollow(LatLng userPos, {double? forceZoom}) {
    try {
      final zoom = forceZoom ?? _mapController.camera.zoom;
      // Di mode navigasi, geser sedikit pusat kamera ke depan motor agar jalan di depan terlihat lebih luas
      if (_isNavigating && _headingUpMap) {
        final headingRad =
            (((_headingNotifier.value % 360.0) + 360.0) % 360.0) *
                math.pi /
                180.0;
        const offsetDeg = 0.00055; // ~60m di depan motor
        final ahead = LatLng(
          userPos.latitude + math.cos(headingRad) * offsetDeg,
          userPos.longitude + math.sin(headingRad) * offsetDeg,
        );
        _mapController.move(ahead, zoom);
      } else {
        _mapController.move(userPos, zoom);
      }
    } catch (_) {}
  }

  // ── Lokasi Customer & High-Frequency Navigation GPS Stream ──
  Future<void> _initLocations() async {
    final cLat = double.tryParse(_task.latKegiatan ?? '') ??
        double.tryParse(_task.latCustomer ?? '');
    final cLon = double.tryParse(_task.lonKegiatan ?? '') ??
        double.tryParse(_task.lonCustomer ?? '');
    if (cLat != null && cLon != null && cLat.abs() > 0.001 && cLon.abs() > 0.001) {
      _customerLatLng = LatLng(cLat, cLon);
    } else {
      _geocodeCustomerAddress();
    }

    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        final ll = LatLng(last.latitude, last.longitude);
        setState(() {
          _rawUserLatLng = ll;
          _displayUserLatLng = ll;
          _speedKmh = last.speed > 0 ? last.speed * 3.6 : 0.0;
        });
        _fitBothPoints();
        _fetchRoadRoute();
      }
    } catch (_) {}

    try {
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      final fresh = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.bestForNavigation,
      ).timeout(const Duration(seconds: 8));
      if (mounted) {
        _applyNewPosition(fresh, animate: false);
        _fitBothPoints(force: true);
        _fetchRoadRoute(force: true);
      }

      // High-frequency GPS stream (setiap 1 detik / setiap 1 meter bergerak)
      final LocationSettings locSettings = defaultTargetPlatform == TargetPlatform.android
          ? AndroidSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 1,
              intervalDuration: const Duration(seconds: 1),
              forceLocationManager: false,
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 2,
            );

      _posSub = Geolocator.getPositionStream(locationSettings: locSettings)
          .listen((pos) {
        if (!mounted) return;
        _applyNewPosition(pos, animate: true);
      }, onError: (_) {});
    } catch (_) {}
  }

  void _applyNewPosition(Position pos, {required bool animate}) {
    // Abaikan bacaan GPS yg akurasinya sangat jelek (>80m) bila sudah punya posisi bagus
    if (_rawUserLatLng != null && pos.accuracy > 80) return;

    final next = LatLng(pos.latitude, pos.longitude);
    final prev = _rawUserLatLng;
    final speedKmh = pos.speed > 0 ? (pos.speed * 3.6) : 0.0;

    // Hitung arah gerak saat melaju cepat atau saat sensor kompas tidak tersedia
    if (speedKmh >= 12.0 && pos.heading > 0) {
      _updateHeadingSmooth(pos.heading);
      if (_isNavigating && _autoFollow && _headingUpMap && _mapReady) {
        _applyHeadingUpCameraRotation(pos.heading);
      }
    } else if (!_hasCompassSensor && prev != null) {
      final moved = Geolocator.distanceBetween(
        prev.latitude,
        prev.longitude,
        next.latitude,
        next.longitude,
      );
      if (moved >= 3.5) {
        final bearing = _calcBearingDeg(prev, next);
        _updateHeadingSmooth(bearing);
        if (_isNavigating && _autoFollow && _headingUpMap && _mapReady) {
          _applyHeadingUpCameraRotation(bearing);
        }
      }
    }

    _rawUserLatLng = next;
    _speedKmh = speedKmh;

    // Smooth gliding animation antar koordinat GPS
    if (animate && _displayUserLatLng != null) {
      final distM = Geolocator.distanceBetween(
        _displayUserLatLng!.latitude,
        _displayUserLatLng!.longitude,
        next.latitude,
        next.longitude,
      );
      if (distM >= 1.0 && distM <= 1500.0) {
        _glideFromLatLng = _displayUserLatLng;
        _glideToLatLng = next;
        _glideCtrl.forward(from: 0.0);
      } else {
        setState(() => _displayUserLatLng = next);
        if (_autoFollow && _mapReady) _moveCameraToFollow(next);
      }
    } else {
      setState(() => _displayUserLatLng = next);
      if (_autoFollow && _mapReady) _moveCameraToFollow(next);
    }

    // Potong rute yg sudah dilewati & cek auto-reroute jika belok keluar rute
    _updateProgressAlongRoute(next);
  }

  void _updateProgressAlongRoute(LatLng userPos) {
    if (_customerLatLng == null) return;
    if (_fullRoadPoints.length < 2) {
      _fetchRoadRoute();
      return;
    }

    // Cari titik terdekat pada polyline rute
    int nearestIdx = 0;
    double nearestDist = double.infinity;
    for (int i = 0; i < _fullRoadPoints.length; i++) {
      final d = Geolocator.distanceBetween(
        userPos.latitude,
        userPos.longitude,
        _fullRoadPoints[i].latitude,
        _fullRoadPoints[i].longitude,
      );
      if (d < nearestDist) {
        nearestDist = d;
        nearestIdx = i;
      }
    }

    // Jika melenceng > 45 meter dari jalur rute, otomatis hitung ulang rute OSRM (throttle 6 dtk)
    if (nearestDist > 45.0) {
      final now = DateTime.now();
      if (now.difference(_lastRerouteAt).inSeconds >= 6) {
        _lastRerouteAt = now;
        _fetchRoadRoute(force: true);
      }
      return;
    }

    // Potong garis di belakang motor sehingga garis biru selalu dimulai dari posisi motor saat ini
    final remaining = <LatLng>[userPos];
    if (nearestIdx + 1 < _fullRoadPoints.length) {
      remaining.addAll(_fullRoadPoints.sublist(nearestIdx + 1));
    } else {
      remaining.add(_customerLatLng!);
    }

    // Hitung ulang sisa jarak jalan & estimasi waktu tempuh
    double remMeters = 0.0;
    for (int i = 0; i < remaining.length - 1; i++) {
      remMeters += Geolocator.distanceBetween(
        remaining[i].latitude,
        remaining[i].longitude,
        remaining[i + 1].latitude,
        remaining[i + 1].longitude,
      );
    }

    // Perbarui langkah belokan aktif berdasarkan kedekatan dengan titik maneuver
    int nextStepIdx = _activeStepIdx;
    if (_navSteps.isNotEmpty) {
      for (int i = _activeStepIdx; i < _navSteps.length - 1; i++) {
        final dToStep = Geolocator.distanceBetween(
          userPos.latitude,
          userPos.longitude,
          _navSteps[i].location.latitude,
          _navSteps[i].location.longitude,
        );
        if (dToStep <= 24.0) {
          nextStepIdx = i + 1;
        }
      }
    }

    final estSpeedMs = _speedKmh >= 8.0 ? (_speedKmh / 3.6) : 7.5; // ~27 km/j fallback
    setState(() {
      _activeRoadPoints = remaining;
      _roadDistanceMeters = remMeters;
      _roadDurationSeconds = (remMeters / estSpeedMs).round().clamp(30, 18000);
      _activeStepIdx = nextStepIdx;
    });
  }

  Future<void> _geocodeCustomerAddress() async {
    if (_task.alamatCustomer.isEmpty && _task.namaCustomer.isEmpty) return;
    if (mounted) setState(() => _isGeocoding = true);
    final queries = [
      '${_task.alamatCustomer}, ${_task.kotaCustomer}, Indonesia',
      '${_task.namaCustomer}, ${_task.kotaCustomer}, Indonesia',
    ];
    for (final q in queries) {
      try {
        final locs = await locationFromAddress(q);
        if (locs.isNotEmpty && mounted) {
          setState(() {
            _customerLatLng = LatLng(locs.first.latitude, locs.first.longitude);
            _isGeocoding = false;
          });
          _fitBothPoints(force: true);
          _fetchRoadRoute(force: true);
          return;
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _isGeocoding = false);
  }

  double _calcBearingDeg(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180.0;
    final lat2 = to.latitude * math.pi / 180.0;
    final dLon = (to.longitude - from.longitude) * math.pi / 180.0;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return (math.atan2(y, x) * 180.0 / math.pi + 360.0) % 360.0;
  }

  // ── OSRM Real Road Routing + Indonesian Turn-by-Turn Steps ──
  Future<void> _fetchRoadRoute({bool force = false}) async {
    final userPos = _rawUserLatLng ?? _displayUserLatLng;
    if (userPos == null || _customerLatLng == null) return;

    if (!force && _lastRoutedUser != null && _fullRoadPoints.isNotEmpty) {
      final moved = Geolocator.distanceBetween(
        _lastRoutedUser!.latitude,
        _lastRoutedUser!.longitude,
        userPos.latitude,
        userPos.longitude,
      );
      if (moved < 25) return;
    }

    _lastRoutedUser = userPos;
    if (mounted) setState(() => _isLoadingRoute = true);

    final urls = [
      'https://router.project-osrm.org/route/v1/driving/'
          '${userPos.longitude},${userPos.latitude};'
          '${_customerLatLng!.longitude},${_customerLatLng!.latitude}'
          '?overview=full&geometries=geojson&steps=true&snapping=any',
      'https://routing.openstreetmap.de/routed-car/route/v1/driving/'
          '${userPos.longitude},${userPos.latitude};'
          '${_customerLatLng!.longitude},${_customerLatLng!.latitude}'
          '?overview=full&geometries=geojson&steps=true&snapping=any',
    ];

    for (final urlStr in urls) {
      try {
        final res = await http
            .get(Uri.parse(urlStr))
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data['code'] == 'Ok' && (data['routes'] as List).isNotEmpty) {
            final route = data['routes'][0];
            final coords = route['geometry']['coordinates'] as List;
            final pts = <LatLng>[userPos];
            for (final c in coords) {
              pts.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
            }
            pts.add(_customerLatLng!);

            // Parse turn-by-turn steps
            final stepsParsed = <_NavStep>[];
            final legs = route['legs'] as List?;
            if (legs != null && legs.isNotEmpty) {
              final rawSteps = legs[0]['steps'] as List? ?? [];
              for (final st in rawSteps) {
                final man = st['maneuver'] as Map<String, dynamic>? ?? {};
                final type = (man['type'] ?? '').toString();
                final mod = (man['modifier'] ?? '').toString();
                final loc = man['location'] as List?;
                final road = (st['name'] ?? '').toString().trim();
                final dist = (st['distance'] as num?)?.toDouble() ?? 0.0;
                if (loc != null && loc.length >= 2) {
                  stepsParsed.add(_NavStep(
                    instruction: _buildIndoInstruction(type, mod, road),
                    roadName: road,
                    maneuverType: type,
                    modifier: mod,
                    distanceMeters: dist,
                    location: LatLng(
                      (loc[1] as num).toDouble(),
                      (loc[0] as num).toDouble(),
                    ),
                  ));
                }
              }
            }

            // Jika HP tidak punya kompas hardware, arahkan motor mengikuti segmen awal jalan
            if (!_hasCompassSensor && _speedKmh < 3.0 && pts.length > 2) {
              LatLng aim = pts[1];
              for (int i = 1; i < math.min(pts.length, 12); i++) {
                if (Geolocator.distanceBetween(
                      userPos.latitude,
                      userPos.longitude,
                      pts[i].latitude,
                      pts[i].longitude,
                    ) >=
                    12) {
                  aim = pts[i];
                  break;
                }
              }
              _updateHeadingSmooth(_calcBearingDeg(userPos, aim));
            }

            if (mounted) {
              setState(() {
                _fullRoadPoints = pts;
                _activeRoadPoints = List<LatLng>.from(pts);
                _navSteps = stepsParsed;
                _activeStepIdx = stepsParsed.length > 1 ? 1 : 0;
                _roadDistanceMeters = (route['distance'] as num?)?.toDouble();
                _roadDurationSeconds = (route['duration'] as num?)?.round();
                _isLoadingRoute = false;
              });
              if (!_initialFitDone && !_isNavigating) {
                _fitBothPoints(force: true);
              }
            }
            return;
          }
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        if (_activeRoadPoints.isEmpty) {
          _fullRoadPoints = [userPos, _customerLatLng!];
          _activeRoadPoints = [userPos, _customerLatLng!];
        }
        _isLoadingRoute = false;
      });
    }
  }

  String _buildIndoInstruction(String type, String modifier, String road) {
    final suffix = road.isNotEmpty ? ' ke $road' : '';
    switch (type) {
      case 'depart':
        return road.isNotEmpty ? 'Mulai di $road' : 'Mulai perjalanan menuju toko';
      case 'arrive':
        return 'Tiba di ${_task.namaCustomer}';
      case 'roundabout':
      case 'rotary':
        return 'Masuk bundaran$suffix';
      case 'fork':
        if (modifier.contains('left')) return 'Ambil cabang kiri$suffix';
        if (modifier.contains('right')) return 'Ambil cabang kanan$suffix';
        return 'Ikuti percabangan$suffix';
      case 'merge':
        return 'Bergabung ke jalur$suffix';
      case 'on ramp':
      case 'off ramp':
        return 'Masuk jalur keluar/masuk$suffix';
      case 'continue':
        return road.isNotEmpty ? 'Lurus terus di $road' : 'Lurus terus';
      default:
        switch (modifier) {
          case 'left':
            return 'Belok kiri$suffix';
          case 'right':
            return 'Belok kanan$suffix';
          case 'sharp left':
            return 'Belok tajam kiri$suffix';
          case 'sharp right':
            return 'Belok tajam kanan$suffix';
          case 'slight left':
            return 'Serong kiri$suffix';
          case 'slight right':
            return 'Serong kanan$suffix';
          case 'uturn':
            return 'Putar balik$suffix';
          default:
            return road.isNotEmpty ? 'Lurus ikuti $road' : 'Lurus terus';
        }
    }
  }

  IconData _maneuverIcon(_NavStep? step) {
    if (step == null) return Icons.navigation_rounded;
    if (step.maneuverType == 'arrive') return Icons.flag_rounded;
    if (step.maneuverType == 'roundabout' || step.maneuverType == 'rotary') {
      return Icons.roundabout_right_rounded;
    }
    final m = step.modifier;
    if (m == 'uturn') return Icons.u_turn_left_rounded;
    if (m == 'sharp left') return Icons.turn_sharp_left_rounded;
    if (m == 'sharp right') return Icons.turn_sharp_right_rounded;
    if (m == 'slight left') return Icons.turn_slight_left_rounded;
    if (m == 'slight right') return Icons.turn_slight_right_rounded;
    if (m == 'left') return Icons.turn_left_rounded;
    if (m == 'right') return Icons.turn_right_rounded;
    return Icons.straight_rounded;
  }

  // ── Navigation Mode Toggle (Google Maps Style In-App) ───
  void _startNavigationMode() {
    HapticFeedback.mediumImpact();
    _setKeepScreenOn(true);
    setState(() {
      _isNavigating = true;
      _autoFollow = true;
      _headingUpMap = true;
    });

    final pos = _displayUserLatLng ?? _rawUserLatLng;
    if (pos != null && _mapReady) {
      final h = _hasCompassSensor ? _compassDeg : _headingNotifier.value;
      _lastAppliedMapRot = -(((h % 360.0) + 360.0) % 360.0);
      try {
        _mapController.moveAndRotate(pos, 17.6, _lastAppliedMapRot);
        _mapRotationNotifier.value = _lastAppliedMapRot;
      } catch (_) {}
    }
    if (_navSteps.isEmpty) {
      _fetchRoadRoute(force: true);
    }
  }

  void _stopNavigationMode() {
    HapticFeedback.lightImpact();
    _setKeepScreenOn(false);
    setState(() {
      _isNavigating = false;
      _autoFollow = false;
      _headingUpMap = false;
    });
    if (_mapReady) {
      try {
        _mapController.rotate(0.0);
        _mapRotationNotifier.value = 0.0;
        _lastAppliedMapRot = 0.0;
      } catch (_) {}
      _fitBothPoints(force: true);
    }
  }

  void _recenterFollow() {
    HapticFeedback.selectionClick();
    setState(() => _autoFollow = true);
    final pos = _displayUserLatLng ?? _rawUserLatLng;
    if (pos != null && _mapReady) {
      if (_isNavigating && _headingUpMap) {
        final h = _hasCompassSensor ? _compassDeg : _headingNotifier.value;
        _lastAppliedMapRot = -(((h % 360.0) + 360.0) % 360.0);
        try {
          _mapController.moveAndRotate(pos, 17.6, _lastAppliedMapRot);
          _mapRotationNotifier.value = _lastAppliedMapRot;
        } catch (_) {}
      } else {
        _mapController.move(pos, 16.8);
      }
    }
  }

  void _resetNorthUp() {
    HapticFeedback.selectionClick();
    setState(() => _headingUpMap = false);
    if (_mapReady) {
      try {
        _mapController.rotate(0.0);
        _mapRotationNotifier.value = 0.0;
        _lastAppliedMapRot = 0.0;
      } catch (_) {}
    }
  }

  void _fitBothPoints({bool force = false}) {
    if (!_mapReady) return;
    if (_initialFitDone && !force) return;

    final userPos = _displayUserLatLng ?? _rawUserLatLng;
    try {
      if (userPos != null && _customerLatLng != null) {
        final pts = _activeRoadPoints.length >= 2
            ? _activeRoadPoints
            : [userPos, _customerLatLng!];
        final bounds = LatLngBounds.fromPoints(pts);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(48, 145, 48, 350),
            maxZoom: 16.5,
          ),
        );
        _initialFitDone = true;
      } else if (_customerLatLng != null) {
        _mapController.move(_customerLatLng!, 15.5);
        _initialFitDone = true;
      } else if (userPos != null) {
        _mapController.move(userPos, 15.5);
        _initialFitDone = true;
      }
    } catch (_) {}
  }

  // ── Helper Metrics & Actions ────────────────────────────
  double? get _directDistanceMeters {
    final u = _displayUserLatLng ?? _rawUserLatLng;
    if (u == null || _customerLatLng == null) return null;
    return Geolocator.distanceBetween(
      u.latitude,
      u.longitude,
      _customerLatLng!.latitude,
      _customerLatLng!.longitude,
    );
  }

  bool get _isInsideGeofence {
    final d = _directDistanceMeters;
    if (d == null) return false;
    return d <= _task.radGeofence.toDouble();
  }

  String _formatMetersShort(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000.0).toStringAsFixed(1)} km';
  }

  String get _formattedRouteEta {
    if (_roadDistanceMeters != null) {
      final distStr = _formatMetersShort(_roadDistanceMeters!);
      final mins = _roadDurationSeconds != null
          ? (_roadDurationSeconds! / 60).round().clamp(1, 300)
          : ((_roadDistanceMeters! / 1000.0 / 28.0) * 60).round().clamp(1, 300);
      return '$distStr • ~$mins mnt';
    }
    final d = _directDistanceMeters;
    if (d == null) return '';
    final mins = ((d / 1000.0 / 25.0) * 60).round().clamp(1, 240);
    return '${_formatMetersShort(d)} • ~$mins mnt';
  }

  String get _etaClockStr {
    final sec = _roadDurationSeconds;
    if (sec == null) return '--:--';
    final eta = DateTime.now().add(Duration(seconds: sec));
    return DateFormat('HH:mm').format(eta);
  }

  String get _cleanAddress {
    final parts = <String>[];
    final a = _task.alamatCustomer.trim();
    final k = _task.kotaCustomer.trim();
    if (a.isNotEmpty && a != '-') parts.add(a);
    if (k.isNotEmpty && k != '-' && !a.toLowerCase().contains(k.toLowerCase())) {
      parts.add(k);
    }
    return parts.isEmpty ? 'Alamat belum dilengkapi' : parts.join(', ');
  }

  String _formatScheduleTime(String raw) {
    try {
      final dt = DateTime.parse(raw);
      return '${DateFormat('HH:mm').format(dt)} WIB';
    } catch (_) {
      return raw;
    }
  }

  String _formatTimeOnly(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    try {
      return DateFormat('HH:mm').format(DateTime.parse(raw));
    } catch (_) {
      return '';
    }
  }

  double? _distanceToCurrentManeuver() {
    final u = _displayUserLatLng ?? _rawUserLatLng;
    if (u == null || _navSteps.isEmpty) return null;
    final idx = _activeStepIdx.clamp(0, _navSteps.length - 1);
    return Geolocator.distanceBetween(
      u.latitude,
      u.longitude,
      _navSteps[idx].location.latitude,
      _navSteps[idx].location.longitude,
    );
  }

  Future<void> _openGoogleMapsExternal() async {
    Uri uri;
    if (_customerLatLng != null) {
      uri = Uri.parse(
        'https://www.google.com/maps/dir/?api=1&destination=${_customerLatLng!.latitude},${_customerLatLng!.longitude}&travelmode=driving',
      );
    } else {
      final q = Uri.encodeComponent('${_task.namaCustomer} $_cleanAddress');
      uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$q');
    }
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _openWhatsApp() async {
    var phone = _task.telpCustomer.replaceAll(RegExp(r'\D'), '');
    if (phone.isEmpty) return;
    if (phone.startsWith('0')) {
      phone = '62${phone.substring(1)}';
    } else if (phone.startsWith('8')) {
      phone = '62$phone';
    }
    final msg = Uri.encodeComponent(
      'Halo ${_task.namaCustomer}, saya dari tim Sales Loewix sedang menuju lokasi kunjungan.',
    );
    final uri = Uri.parse('https://wa.me/$phone?text=$msg');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _callCustomer() async {
    final phone = _task.telpCustomer.replaceAll(RegExp(r'[^0-9+]'), '');
    if (phone.isEmpty) return;
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _openDetailAndActions() async {
    HapticFeedback.lightImpact();
    await Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => TaskDetailPage(task: _task),
        transitionsBuilder: (_, anim, __, child) => SlideTransition(
          position: Tween(begin: const Offset(0, 0.12), end: Offset.zero)
              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: FadeTransition(opacity: anim, child: child),
        ),
        transitionDuration: const Duration(milliseconds: 260),
      ),
    );

    if (!mounted) return;
    final prov = context.read<SalesProvider>();
    for (final item in prov.tasks) {
      if (item.kegiatanId == _task.kegiatanId) {
        setState(() => _task = item);
        break;
      }
    }
  }

  Future<void> _refreshAll() async {
    HapticFeedback.selectionClick();
    try {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.bestForNavigation,
      ).timeout(const Duration(seconds: 7));
      if (mounted) _applyNewPosition(pos, animate: true);
    } catch (_) {}
    await _fetchRoadRoute(force: true);
    if (!_isNavigating) _fitBothPoints(force: true);
  }

  // ── Live Compass-Driven 3D Motor Marker (60 FPS) ────────
  Widget _build3DMotorMarker() {
    final isMoving = _speedKmh >= 3.0;
    final accentColor = isMoving ? AppColors.primary : const Color(0xFF10B981);
    final labelText = isMoving
        ? 'Anda • ${_speedKmh.round()} km/j'
        : 'Anda';

    return SizedBox(
      width: 100,
      height: 108,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          // Dual Sonar Pulse Rings
          AnimatedBuilder(
            animation: _pulseCtrl,
            builder: (_, __) {
              final v1 = _pulseCtrl.value;
              final v2 = (v1 + 0.5) % 1.0;
              return Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: 34 + (v1 * 50),
                    height: 34 + (v1 * 50),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accentColor.withOpacity((1.0 - v1) * 0.22),
                      border: Border.all(
                        color: accentColor.withOpacity((1.0 - v1) * 0.58),
                        width: 1.8,
                      ),
                    ),
                  ),
                  Container(
                    width: 34 + (v2 * 50),
                    height: 34 + (v2 * 50),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: accentColor.withOpacity((1.0 - v2) * 0.36),
                        width: 1.4,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),

          // Ground ambient shadow
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF0F172A).withOpacity(0.28),
                  blurRadius: 12,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),

          // Live 60FPS Compass Rotation:
          // Because Marker(rotate: true) keeps this widget upright to screen,
          // rotating the bike by (compassDeg + mapCameraRotationDeg) guarantees:
          // - North-Up map (rot=0): North=0° (up), East=90° (right), South=180° (down), West=270° (left)
          // - Heading-Up nav map (rot=-compassDeg): bike points straight UP along road ahead!
          ValueListenableBuilder<double>(
            valueListenable: _headingNotifier,
            builder: (_, headingDeg, __) {
              return ValueListenableBuilder<double>(
                valueListenable: _mapRotationNotifier,
                builder: (_, mapRotDeg, __) {
                  final visualDeg = headingDeg + mapRotDeg;
                  return Transform.rotate(
                    angle: visualDeg * math.pi / 180.0,
                    alignment: Alignment.center,
                    child: Stack(
                      alignment: Alignment.center,
                      clipBehavior: Clip.none,
                      children: [
                        CustomPaint(
                          size: const Size(90, 96),
                          painter: _HeadlightConePainter(accentColor: accentColor),
                        ),
                        Image.asset(
                          'assets/images/sales_motor_3d.png',
                          width: 60,
                          height: 60,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.high,
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),

          // Always-Upright Horizontal Dark-Navy Label
          Positioned(
            top: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: AppColors.navy.withOpacity(0.92),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withOpacity(0.25),
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.26),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accentColor,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    labelText,
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: 0.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── 3D Glossy Customer Store Pin + ETA Callout ──────────
  Widget _buildCustomerPinMarker() {
    final etaText = _formattedRouteEta;
    final inZone = _isInsideGeofence;
    final pinColors = _task.selesai
        ? const [Color(0xFF10B981), Color(0xFF047857)]
        : (_task.sedangBerjalan
            ? const [Color(0xFFF59E0B), Color(0xFFD97706)]
            : const [Color(0xFFEF4444), Color(0xFFB91C1C)]);

    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Container(
          constraints: const BoxConstraints(maxWidth: 165),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: inZone ? AppColors.success : AppColors.border,
              width: inZone ? 1.5 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: AppColors.navy.withOpacity(0.18),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _task.namaCustomer,
                style: S.micro(AppColors.navy)
                    .copyWith(fontWeight: FontWeight.w800),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              if (etaText.isNotEmpty) ...[
                const SizedBox(height: 1),
                Text(
                  inZone ? '✓ Dalam Radius' : etaText,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    color: inZone ? AppColors.success : AppColors.primary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 4),
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: LinearGradient(
              colors: pinColors,
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: pinColors.last.withOpacity(0.45),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(
            _task.selesai ? Icons.check_rounded : Icons.storefront_rounded,
            color: Colors.white,
            size: 19,
          ),
        ),
        CustomPaint(
          size: const Size(12, 7),
          painter: _PinPointerPainter(color: Colors.white),
        ),
      ],
    );
  }

  int get _activeProgressStep {
    if (_task.selesai) return 3;
    if (_task.sedangBerjalan) return 2;
    if (_isInsideGeofence) return 1;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final t = _task;
    final topPad = MediaQuery.of(context).padding.top;
    final bottomPad = MediaQuery.of(context).padding.bottom;
    final userPos = _displayUserLatLng ?? _rawUserLatLng;

    final Color statusColor;
    final String statusTitle;
    final String statusChipText;
    final String ctaLabel;
    final List<Color> ctaGrad;
    final IconData ctaIcon;

    if (t.selesai) {
      statusColor = AppColors.success;
      statusTitle = 'Kunjungan Selesai';
      statusChipText = 'SELESAI';
      ctaLabel = 'Detail & Laporan';
      ctaGrad = const [Color(0xFF0F172A), Color(0xFF1E3A8A)];
      ctaIcon = Icons.assignment_turned_in_rounded;
    } else if (t.sedangBerjalan) {
      final ci = _formatTimeOnly(t.ciAt);
      statusColor = AppColors.warning;
      statusTitle = ci.isNotEmpty ? 'Sedang Visit (IN $ci)' : 'Sedang Visit';
      statusChipText = 'VISIT AKTIF';
      ctaLabel = 'Detail & Clock Out';
      ctaGrad = const [Color(0xFF059669), Color(0xFF0D9488)];
      ctaIcon = Icons.logout_rounded;
    } else if (_isInsideGeofence) {
      statusColor = AppColors.success;
      statusTitle = 'Tiba di Lokasi Toko';
      statusChipText = 'SIAP CLOCK IN';
      ctaLabel = 'Clock In Sekarang';
      ctaGrad = const [Color(0xFF059669), Color(0xFF10B981)];
      ctaIcon = Icons.login_rounded;
    } else {
      statusColor = AppColors.primary;
      statusTitle = 'Jadwal Siap Kunjungan';
      statusChipText = 'KUNJUNGAN';
      ctaLabel = 'Detail & Aksi';
      ctaGrad = const [Color(0xFF1D4ED8), Color(0xFF2563EB)];
      ctaIcon = Icons.touch_app_rounded;
    }

    final routeLinePoints = _activeRoadPoints.length >= 2
        ? _activeRoadPoints
        : (userPos != null && _customerLatLng != null
            ? [userPos, _customerLatLng!]
            : <LatLng>[]);

    final directDist = _directDistanceMeters;
    final _NavStep? currentStep = _navSteps.isNotEmpty
        ? _navSteps[_activeStepIdx.clamp(0, _navSteps.length - 1)]
        : null;
    final _NavStep? nextStep =
        (_navSteps.isNotEmpty && _activeStepIdx + 1 < _navSteps.length)
            ? _navSteps[_activeStepIdx + 1]
            : null;
    final distToTurn = _distanceToCurrentManeuver();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          // ═══════════════════════════════════════════════════
          // 1. FULL-SCREEN LIVE MAP (GOOGLE MAPS / SATELIT)
          // ═══════════════════════════════════════════════════
          Positioned.fill(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _customerLatLng ??
                    userPos ??
                    const LatLng(-6.2088, 106.8456),
                initialZoom: 14.8,
                maxZoom: 20,
                minZoom: 4,
                onMapReady: () {
                  _mapReady = true;
                  _fitBothPoints(force: true);
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: _isSatellite
                      ? 'https://{s}.google.com/vt/lyrs=y&hl=id&x={x}&y={y}&z={z}'
                      : 'https://{s}.google.com/vt/lyrs=m&hl=id&x={x}&y={y}&z={z}',
                  subdomains: const ['mt0', 'mt1', 'mt2', 'mt3'],
                  userAgentPackageName: 'com.loewix.sales',
                ),

                // Geofence Check-In Radius Circle
                if (_customerLatLng != null)
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: _customerLatLng!,
                        radius: t.radGeofence.toDouble(),
                        useRadiusInMeter: true,
                        color: (_isInsideGeofence
                                ? AppColors.success
                                : AppColors.primary)
                            .withOpacity(0.14),
                        borderColor: _isInsideGeofence
                            ? AppColors.success
                            : AppColors.primary,
                        borderStrokeWidth: 2,
                      ),
                    ],
                  ),

                // Glowing Royal-Blue Road Route Polyline
                if (routeLinePoints.length >= 2)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: routeLinePoints,
                        strokeWidth: _isNavigating ? 12.0 : 9.5,
                        color: AppColors.primary.withOpacity(0.24),
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                      Polyline(
                        points: routeLinePoints,
                        strokeWidth: _isNavigating ? 6.2 : 4.8,
                        color: AppColors.primary,
                        borderColor: Colors.white,
                        borderStrokeWidth: 1.6,
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                    ],
                  ),

                // Markers — BOTH use rotate: true so labels stay 100% upright!
                MarkerLayer(
                  markers: [
                    if (_customerLatLng != null)
                      Marker(
                        point: _customerLatLng!,
                        width: 170,
                        height: 98,
                        rotate: true,
                        alignment: Alignment.topCenter,
                        child: _buildCustomerPinMarker(),
                      ),
                    if (userPos != null)
                      Marker(
                        point: userPos,
                        width: 100,
                        height: 108,
                        rotate: true,
                        alignment: Alignment.center,
                        child: _build3DMotorMarker(),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // ═══════════════════════════════════════════════════
          // 2. TOP OVERLAY: TURN-BY-TURN BANNER OR HEADER PILL
          // ═══════════════════════════════════════════════════
          Positioned(
            top: topPad + 10,
            left: 14,
            right: 14,
            child: _isNavigating
                ? _buildTurnByTurnBanner(currentStep, nextStep, distToTurn)
                : _buildPreviewTopHeader(
                    t, statusColor, statusChipText, directDist),
          ),

          // ═══════════════════════════════════════════════════
          // 3. FLOATING RIGHT MAP CONTROLS + RECENTER PILL
          // ═══════════════════════════════════════════════════
          Positioned(
            right: 14,
            bottom: (_isNavigating ? 128 : 318) + bottomPad,
            child: Column(
              children: [
                // Compass North / Heading Toggle
                ValueListenableBuilder<double>(
                  valueListenable: _mapRotationNotifier,
                  builder: (_, mapRot, __) {
                    final isRotated = mapRot.abs() > 2.0;
                    return _FloatingMapFab(
                      icon: Icons.explore_rounded,
                      color: isRotated ? Colors.white : AppColors.navy,
                      bgColor: isRotated ? AppColors.navy : Colors.white,
                      tooltip: isRotated
                          ? 'Reset Utara ke Atas'
                          : 'Kompas Aktif (Ikut Arah HP)',
                      onTap: isRotated
                          ? _resetNorthUp
                          : () {
                              setState(() {
                                _headingUpMap = !_headingUpMap;
                                if (_headingUpMap) {
                                  _autoFollow = true;
                                  _applyHeadingUpCameraRotation(_compassDeg);
                                }
                              });
                            },
                    );
                  },
                ),
                const SizedBox(height: 8),
                _FloatingMapFab(
                  icon: _isSatellite
                      ? Icons.map_rounded
                      : Icons.satellite_alt_rounded,
                  color: _isSatellite ? Colors.white : AppColors.navy,
                  bgColor: _isSatellite ? AppColors.primary : Colors.white,
                  tooltip: _isSatellite ? 'Mode Peta' : 'Mode Satelit',
                  onTap: () => setState(() => _isSatellite = !_isSatellite),
                ),
                if (!_isNavigating) ...[
                  const SizedBox(height: 8),
                  _FloatingMapFab(
                    icon: Icons.fit_screen_rounded,
                    color: AppColors.navy,
                    tooltip: 'Lihat Rute Penuh',
                    onTap: () => _fitBothPoints(force: true),
                  ),
                ],
                const SizedBox(height: 8),
                _FloatingMapFab(
                  icon: _autoFollow
                      ? Icons.gps_fixed_rounded
                      : Icons.my_location_rounded,
                  color: _autoFollow ? Colors.white : AppColors.primary,
                  bgColor: _autoFollow ? AppColors.primary : Colors.white,
                  tooltip: 'Ikuti Posisi Motor Saya',
                  onTap: _recenterFollow,
                ),
                if (!_isNavigating) ...[
                  const SizedBox(height: 8),
                  _FloatingMapFab(
                    icon: Icons.location_on_rounded,
                    color: AppColors.error,
                    tooltip: 'Lokasi Toko Customer',
                    onTap: () {
                      setState(() => _autoFollow = false);
                      if (_customerLatLng != null) {
                        _mapController.move(_customerLatLng!, 16.5);
                      }
                    },
                  ),
                ],
              ],
            ),
          ),

          // Floating "Pusatkan Kembali" Pill when user pans map during Navigation
          if (_isNavigating && !_autoFollow)
            Positioned(
              left: 16,
              bottom: 128 + bottomPad,
              child: GestureDetector(
                onTap: _recenterFollow,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.primary, width: 1.5),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.navy.withOpacity(0.20),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.my_location_rounded,
                          size: 18, color: AppColors.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Pusatkan Kembali',
                        style: S.bodySm(AppColors.primary)
                            .copyWith(fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // ═══════════════════════════════════════════════════
          // 4. BOTTOM PANEL: COMPACT NAV HUD OR FULL BOTTOM SHEET
          // ═══════════════════════════════════════════════════
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _isNavigating
                ? _buildCompactNavHud(bottomPad)
                : _buildPreviewBottomSheet(
                    t,
                    bottomPad,
                    statusColor,
                    statusTitle,
                    ctaLabel,
                    ctaGrad,
                    ctaIcon,
                  ),
          ),
        ],
      ),
    );
  }

  // ── Turn-by-Turn Top Banner (Mode Navigasi Aktif) ───────
  Widget _buildTurnByTurnBanner(
    _NavStep? currentStep,
    _NavStep? nextStep,
    double? distToTurn,
  ) {
    final distLabel = distToTurn != null
        ? _formatMetersShort(distToTurn)
        : (currentStep != null
            ? _formatMetersShort(currentStep.distanceMeters)
            : 'Ikuti rute');
    final instr = _isInsideGeofence
        ? 'Anda sudah tiba di area ${_task.namaCustomer}!'
        : (currentStep?.instruction ?? 'Ikuti jalur biru menuju ${_task.namaCustomer}');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: BoxDecoration(
            gradient: _isInsideGeofence
                ? const LinearGradient(
                    colors: [Color(0xFF047857), Color(0xFF059669)],
                  )
                : AppColors.gradientHeader,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: AppColors.navy.withOpacity(0.32),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  _isInsideGeofence
                      ? Icons.verified_rounded
                      : _maneuverIcon(currentStep),
                  color: Colors.white,
                  size: 28,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isInsideGeofence ? 'TIBA DI TUJUAN' : distLabel,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      instr,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFE2E8F0),
                        height: 1.25,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _CircleIconBtn(
                icon: Icons.refresh_rounded,
                size: 18,
                bg: Colors.white.withOpacity(0.16),
                fg: Colors.white,
                onTap: _refreshAll,
              ),
            ],
          ),
        ),
        if (nextStep != null && !_isInsideGeofence) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.navy.withOpacity(0.88),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Berikutnya:',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(_maneuverIcon(nextStep), size: 14, color: Colors.white),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 210),
                    child: Text(
                      nextStep.instruction,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ── Compact Bottom HUD (Mode Navigasi Aktif) ────────────
  Widget _buildCompactNavHud(double bottomPad) {
    final remDist = _roadDistanceMeters != null
        ? _formatMetersShort(_roadDistanceMeters!)
        : (_directDistanceMeters != null
            ? _formatMetersShort(_directDistanceMeters!)
            : '--');
    final remMins = _roadDurationSeconds != null
        ? '${(_roadDurationSeconds! / 60).round().clamp(1, 300)} mnt'
        : '--';

    return Container(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 14 + bottomPad),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withOpacity(0.18),
            blurRadius: 24,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: Row(
        children: [
          // Live Speedometer Badge
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: AppColors.navy,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '${_speedKmh.round()}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    height: 1.0,
                  ),
                ),
                const Text(
                  'km/j',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),

          // Live ETA & Distance
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _isInsideGeofence ? 'Dalam Area Check-In ✓' : remMins,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: _isInsideGeofence
                        ? AppColors.success
                        : AppColors.navy,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$remDist • Tiba $_etaClockStr WIB',
                  style: S.caption(AppColors.textSecondary)
                      .copyWith(fontWeight: FontWeight.w700),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          // Quick Clock In / Detail Button
          GestureDetector(
            onTap: _openDetailAndActions,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                gradient: _isInsideGeofence
                    ? const LinearGradient(
                        colors: [Color(0xFF059669), Color(0xFF10B981)])
                    : AppColors.gradientPrimary,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                _task.sedangBerjalan
                    ? 'Clock Out'
                    : (_isInsideGeofence ? 'Clock In' : 'Aksi'),
                style: S.btnSm(Colors.white).copyWith(fontWeight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Exit Navigation Button
          _CircleIconBtn(
            icon: Icons.close_rounded,
            size: 20,
            bg: AppColors.errorBg,
            fg: AppColors.error,
            onTap: _stopNavigationMode,
          ),
        ],
      ),
    );
  }

  // ── Preview Mode Top Header ─────────────────────────────
  Widget _buildPreviewTopHeader(
    VisitTask t,
    Color statusColor,
    String statusChipText,
    double? directDist,
  ) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.96),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: AppColors.border.withOpacity(0.9)),
            boxShadow: [
              BoxShadow(
                color: AppColors.navy.withOpacity(0.12),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              _CircleIconBtn(
                icon: Icons.arrow_back_ios_new_rounded,
                size: 16,
                bg: AppColors.bg,
                fg: AppColors.navy,
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            t.kode?.isNotEmpty == true
                                ? t.kode!
                                : 'KJG-${t.kegiatanId}',
                            style: S.bodySm(AppColors.navy)
                                .copyWith(fontWeight: FontWeight.w800),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: statusColor.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            statusChipText,
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: statusColor,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      t.namaCustomer,
                      style: S.caption(AppColors.textSecondary)
                          .copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _CircleIconBtn(
                icon: _isLoadingRoute
                    ? Icons.sync_rounded
                    : Icons.refresh_rounded,
                size: 18,
                bg: AppColors.bg,
                fg: AppColors.navy,
                onTap: _refreshAll,
              ),
              const SizedBox(width: 6),
              _CircleIconBtn(
                icon: Icons.open_in_new_rounded,
                size: 17,
                bg: AppColors.primarySoft,
                fg: AppColors.primary,
                onTap: _openGoogleMapsExternal,
              ),
            ],
          ),
        ),

        // Live Telemetry Capsule (Distance, ETA, Geofence)
        if (_formattedRouteEta.isNotEmpty || _isGeocoding) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.navy.withOpacity(0.90),
              borderRadius: BorderRadius.circular(999),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.20),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _isInsideGeofence
                      ? Icons.verified_rounded
                      : Icons.route_rounded,
                  size: 14,
                  color: _isInsideGeofence
                      ? const Color(0xFF34D399)
                      : const Color(0xFF60A5FA),
                ),
                const SizedBox(width: 6),
                Text(
                  _isGeocoding
                      ? 'Mencari koordinat toko...'
                      : _formattedRouteEta,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                if (directDist != null && !_isGeocoding) ...[
                  Container(
                    width: 1,
                    height: 11,
                    margin: const EdgeInsets.symmetric(horizontal: 8),
                    color: Colors.white24,
                  ),
                  Text(
                    _isInsideGeofence
                        ? 'Dalam Area Check-In ✓'
                        : 'Radius ${t.radGeofence}m',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: _isInsideGeofence
                          ? const Color(0xFF34D399)
                          : const Color(0xFFCBD5E1),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ── Preview Mode Corporate Bottom Sheet ─────────────────
  Widget _buildPreviewBottomSheet(
    VisitTask t,
    double bottomPad,
    Color statusColor,
    String statusTitle,
    String ctaLabel,
    List<Color> ctaGrad,
    IconData ctaIcon,
  ) {
    return Container(
      padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + bottomPad),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withOpacity(0.16),
            blurRadius: 28,
            offset: const Offset(0, -8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 42,
              height: 4.5,
              decoration: BoxDecoration(
                color: AppColors.borderLight,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Status Row + Schedule Time Pill
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusColor,
                  boxShadow: [
                    BoxShadow(
                      color: statusColor.withOpacity(0.45),
                      blurRadius: 6,
                      spreadRadius: 1,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  statusTitle,
                  style: S.h3(AppColors.navy)
                      .copyWith(fontWeight: FontWeight.w800),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.access_time_rounded,
                        size: 13, color: AppColors.textSecondary),
                    const SizedBox(width: 4),
                    Text(
                      _formatScheduleTime(t.jadwal),
                      style: S.micro(AppColors.navy)
                          .copyWith(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Customer Mini Card
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    gradient: AppColors.gradientHeader,
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withOpacity(0.24),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.storefront_rounded,
                    color: Colors.white,
                    size: 23,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.namaCustomer,
                        style: S.bodyLg(AppColors.navy)
                            .copyWith(fontWeight: FontWeight.w800),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          const Icon(Icons.location_on_outlined,
                              size: 13, color: AppColors.textMuted),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              _cleanAddress,
                              style: S.caption(AppColors.textSecondary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (t.telpCustomer.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  _CircleIconBtn(
                    icon: Icons.chat_rounded,
                    size: 18,
                    bg: AppColors.successBg,
                    fg: AppColors.success,
                    onTap: _openWhatsApp,
                  ),
                  const SizedBox(width: 6),
                  _CircleIconBtn(
                    icon: Icons.call_rounded,
                    size: 18,
                    bg: AppColors.primarySoft,
                    fg: AppColors.primary,
                    onTap: _callCustomer,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 4-Step Progress Stepper
          _VisitProgressStepper(activeStep: _activeProgressStep),
          const SizedBox(height: 16),

          // Dual Action Bar: In-App Live Navigation + Buka Detail & Aksi
          Row(
            children: [
              if (!t.selesai && _customerLatLng != null) ...[
                GestureDetector(
                  onTap: _startNavigationMode,
                  child: Container(
                    height: 54,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: AppColors.navy,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.navy.withOpacity(0.28),
                          blurRadius: 12,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.navigation_rounded,
                            color: Color(0xFF34D399), size: 20),
                        SizedBox(width: 7),
                        Text(
                          'Mulai',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: GestureDetector(
                  onTap: _openDetailAndActions,
                  child: Container(
                    height: 54,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: ctaGrad,
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: ctaGrad.last.withOpacity(0.36),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.18),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(ctaIcon, color: Colors.white, size: 17),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            ctaLabel,
                            style: S.btn(Colors.white),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── 4-Step Progress Stepper ─────────────────────────────
class _VisitProgressStepper extends StatelessWidget {
  final int activeStep;
  const _VisitProgressStepper({required this.activeStep});

  @override
  Widget build(BuildContext context) {
    const steps = [
      (icon: Icons.two_wheeler_rounded, label: 'Menuju Lokasi'),
      (icon: Icons.location_on_rounded, label: 'Tiba (Clock In)'),
      (icon: Icons.storefront_rounded, label: 'Kunjungan'),
      (icon: Icons.verified_rounded, label: 'Selesai'),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: List.generate(steps.length * 2 - 1, (idx) {
        if (idx.isOdd) {
          final leftStep = idx ~/ 2;
          final completed = activeStep > leftStep;
          return Expanded(
            child: Container(
              height: 2.5,
              margin: const EdgeInsets.only(top: 15),
              decoration: BoxDecoration(
                color: completed ? AppColors.primary : AppColors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          );
        }

        final stepIdx = idx ~/ 2;
        final isDone = stepIdx < activeStep;
        final isCurrent = stepIdx == activeStep;
        final color = isDone
            ? AppColors.success
            : (isCurrent ? AppColors.primary : AppColors.textHint);

        return SizedBox(
          width: 72,
          child: Column(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (isDone || isCurrent)
                      ? color
                      : const Color(0xFFF1F5F9),
                  border: Border.all(
                    color: (isDone || isCurrent)
                        ? color.withOpacity(0.25)
                        : AppColors.border,
                    width: isCurrent ? 3 : 1,
                  ),
                  boxShadow: isCurrent
                      ? [
                          BoxShadow(
                            color: color.withOpacity(0.32),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ]
                      : [],
                ),
                child: Icon(
                  isDone ? Icons.check_rounded : steps[stepIdx].icon,
                  size: 16,
                  color: (isDone || isCurrent)
                      ? Colors.white
                      : AppColors.textMuted,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                steps[stepIdx].label,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight:
                      (isCurrent || isDone) ? FontWeight.w800 : FontWeight.w600,
                  color: (isCurrent || isDone)
                      ? (isCurrent ? AppColors.primary : AppColors.navy)
                      : AppColors.textMuted,
                ),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        );
      }),
    );
  }
}

// ── Reusable Floating Controls ──────────────────────────
class _CircleIconBtn extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color bg;
  final Color fg;
  final VoidCallback onTap;
  const _CircleIconBtn({
    required this.icon,
    required this.size,
    required this.bg,
    required this.fg,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: bg,
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(icon, size: size, color: fg),
        ),
      ),
    );
  }
}

class _FloatingMapFab extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color bgColor;
  final String tooltip;
  final VoidCallback onTap;
  const _FloatingMapFab({
    required this.icon,
    required this.color,
    this.bgColor = Colors.white,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bgColor,
        shape: const CircleBorder(),
        elevation: 5,
        shadowColor: AppColors.navy.withOpacity(0.22),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, color: color, size: 21),
          ),
        ),
      ),
    );
  }
}

// ── LED Headlight Cone Painter (rotates with 3D Motor) ──
class _HeadlightConePainter extends CustomPainter {
  final Color accentColor;
  const _HeadlightConePainter({required this.accentColor});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2 - 4);
    final radius = size.height * 0.56;
    const sweep = 0.68;
    const startAngle = -math.pi / 2 - sweep / 2;

    final path = Path()
      ..moveTo(center.dx, center.dy)
      ..arcTo(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweep,
        false,
      )
      ..close();

    final paint = Paint()
      ..shader = ui.Gradient.radial(
        center,
        radius,
        [
          const Color(0xFFFFFBEB).withOpacity(0.72),
          accentColor.withOpacity(0.24),
          accentColor.withOpacity(0.0),
        ],
        [0.0, 0.45, 1.0],
      );

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _HeadlightConePainter old) =>
      old.accentColor != accentColor;
}

class _PinPointerPainter extends CustomPainter {
  final Color color;
  const _PinPointerPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PinPointerPainter old) => old.color != color;
}
