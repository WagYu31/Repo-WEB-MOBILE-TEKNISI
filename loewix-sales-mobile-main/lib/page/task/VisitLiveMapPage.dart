import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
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

class VisitLiveMapPage extends StatefulWidget {
  final VisitTask task;
  const VisitLiveMapPage({super.key, required this.task});

  @override
  State<VisitLiveMapPage> createState() => _VisitLiveMapPageState();
}

class _VisitLiveMapPageState extends State<VisitLiveMapPage>
    with TickerProviderStateMixin {
  late VisitTask _task;
  final MapController _mapController = MapController();

  LatLng? _userLatLng;
  LatLng? _customerLatLng;
  double _speedKmh = 0.0;
  double _headingDeg = 22.0;
  bool _isSatellite = false;
  bool _isLoadingRoute = false;
  bool _isGeocoding = false;
  bool _mapReady = false;
  bool _initialFitDone = false;

  // OSRM real road route state
  List<LatLng> _roadPoints = [];
  double? _roadDistanceMeters;
  int? _roadDurationSeconds;
  LatLng? _lastRoutedUser;

  StreamSubscription<Position>? _posSub;
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _task = widget.task;
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2100),
    )..repeat();
    _initLocations();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  // ── Lokasi Customer & Live GPS Stream ───────────────────
  Future<void> _initLocations() async {
    // 1. Prioritaskan koordinat kegiatan, fallback koordinat customer
    final cLat = double.tryParse(_task.latKegiatan ?? '') ??
        double.tryParse(_task.latCustomer ?? '');
    final cLon = double.tryParse(_task.lonKegiatan ?? '') ??
        double.tryParse(_task.lonCustomer ?? '');
    if (cLat != null && cLon != null && cLat.abs() > 0.001 && cLon.abs() > 0.001) {
      _customerLatLng = LatLng(cLat, cLon);
    } else {
      _geocodeCustomerAddress();
    }

    // 2. Ambil posisi terakhir segera agar peta langsung responsif
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        setState(() {
          _userLatLng = LatLng(last.latitude, last.longitude);
          _speedKmh = (last.speed > 0 ? last.speed * 3.6 : 0.0);
        });
        _fitBothPoints();
        _fetchRoadRoute();
      }
    } catch (_) {}

    // 3. Posisi GPS segar + live stream
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
      final fresh = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      ).timeout(const Duration(seconds: 8));
      if (mounted) {
        _applyNewPosition(fresh);
        _fitBothPoints(force: true);
        _fetchRoadRoute(force: true);
      }

      _posSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen((pos) {
        if (!mounted) return;
        _applyNewPosition(pos);
        _fetchRoadRoute();
      }, onError: (_) {});
    } catch (_) {}
  }

  void _applyNewPosition(Position pos) {
    final next = LatLng(pos.latitude, pos.longitude);
    double nextHeading = _headingDeg;

    if (pos.heading > 0 && pos.speed >= 1.2) {
      nextHeading = pos.heading;
    } else if (_userLatLng != null) {
      final moved = Geolocator.distanceBetween(
        _userLatLng!.latitude,
        _userLatLng!.longitude,
        next.latitude,
        next.longitude,
      );
      if (moved >= 5.0) {
        nextHeading = _calcBearingDeg(_userLatLng!, next);
      }
    } else if (_customerLatLng != null) {
      nextHeading = _calcBearingDeg(next, _customerLatLng!);
    }

    setState(() {
      _userLatLng = next;
      _speedKmh = pos.speed > 0 ? (pos.speed * 3.6) : 0.0;
      _headingDeg = nextHeading;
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

  // ── OSRM Real Road Routing ──────────────────────────────
  Future<void> _fetchRoadRoute({bool force = false}) async {
    if (_userLatLng == null || _customerLatLng == null) return;

    if (!force && _lastRoutedUser != null && _roadPoints.isNotEmpty) {
      final moved = Geolocator.distanceBetween(
        _lastRoutedUser!.latitude,
        _lastRoutedUser!.longitude,
        _userLatLng!.latitude,
        _userLatLng!.longitude,
      );
      if (moved < 25) return;
    }

    _lastRoutedUser = _userLatLng;
    if (mounted) setState(() => _isLoadingRoute = true);

    final urls = [
      'https://router.project-osrm.org/route/v1/driving/'
          '${_userLatLng!.longitude},${_userLatLng!.latitude};'
          '${_customerLatLng!.longitude},${_customerLatLng!.latitude}'
          '?overview=full&geometries=geojson&snapping=any',
      'https://routing.openstreetmap.de/routed-car/route/v1/driving/'
          '${_userLatLng!.longitude},${_userLatLng!.latitude};'
          '${_customerLatLng!.longitude},${_customerLatLng!.latitude}'
          '?overview=full&geometries=geojson&snapping=any',
    ];

    for (final urlStr in urls) {
      try {
        final res = await http
            .get(Uri.parse(urlStr))
            .timeout(const Duration(seconds: 6));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data['code'] == 'Ok' && (data['routes'] as List).isNotEmpty) {
            final route = data['routes'][0];
            final coords = route['geometry']['coordinates'] as List;
            final pts = <LatLng>[_userLatLng!];
            for (final c in coords) {
              pts.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
            }
            pts.add(_customerLatLng!);

            // Arahkan hidung 3D motor mengikuti belokan awal jalan bila sedang berhenti
            double roadHeading = _headingDeg;
            if (_speedKmh < 3.0 && pts.length > 2) {
              LatLng aim = pts[1];
              for (int i = 1; i < math.min(pts.length, 12); i++) {
                final d = Geolocator.distanceBetween(
                  _userLatLng!.latitude,
                  _userLatLng!.longitude,
                  pts[i].latitude,
                  pts[i].longitude,
                );
                if (d >= 12) {
                  aim = pts[i];
                  break;
                }
              }
              roadHeading = _calcBearingDeg(_userLatLng!, aim);
            }

            if (mounted) {
              setState(() {
                _roadPoints = pts;
                _roadDistanceMeters = (route['distance'] as num?)?.toDouble();
                _roadDurationSeconds = (route['duration'] as num?)?.round();
                _headingDeg = roadHeading;
                _isLoadingRoute = false;
              });
              if (!_initialFitDone) _fitBothPoints(force: true);
            }
            return;
          }
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        if (_roadPoints.isEmpty) {
          _roadPoints = [_userLatLng!, _customerLatLng!];
        }
        _isLoadingRoute = false;
      });
    }
  }

  void _fitBothPoints({bool force = false}) {
    if (!_mapReady) return;
    if (_initialFitDone && !force) return;

    try {
      if (_userLatLng != null && _customerLatLng != null) {
        final pts = _roadPoints.isNotEmpty
            ? _roadPoints
            : [_userLatLng!, _customerLatLng!];
        final bounds = LatLngBounds.fromPoints(pts);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(48, 140, 48, 345),
            maxZoom: 16.5,
          ),
        );
        _initialFitDone = true;
      } else if (_customerLatLng != null) {
        _mapController.move(_customerLatLng!, 15.5);
        _initialFitDone = true;
      } else if (_userLatLng != null) {
        _mapController.move(_userLatLng!, 15.5);
        _initialFitDone = true;
      }
    } catch (_) {}
  }

  // ── Helper Metrics & Actions ────────────────────────────
  double? get _directDistanceMeters {
    if (_userLatLng == null || _customerLatLng == null) return null;
    return Geolocator.distanceBetween(
      _userLatLng!.latitude,
      _userLatLng!.longitude,
      _customerLatLng!.latitude,
      _customerLatLng!.longitude,
    );
  }

  bool get _isInsideGeofence {
    final d = _directDistanceMeters;
    if (d == null) return false;
    return d <= _task.radGeofence.toDouble();
  }

  String get _formattedRouteEta {
    if (_roadDistanceMeters != null) {
      final km = (_roadDistanceMeters! / 1000.0);
      final distStr = km < 1.0
          ? '${_roadDistanceMeters!.round()} m'
          : '${km.toStringAsFixed(1)} km';
      final mins = _roadDurationSeconds != null
          ? (_roadDurationSeconds! / 60).round().clamp(1, 300)
          : ((km / 28.0) * 60).round().clamp(1, 300);
      return '$distStr • ~$mins mnt';
    }
    final d = _directDistanceMeters;
    if (d == null) return '';
    if (d < 1000) return '${d.round()} m • ~1 mnt';
    final km = d / 1000.0;
    final mins = ((km / 25.0) * 60).round().clamp(1, 240);
    return '${km.toStringAsFixed(1)} km • ~$mins mnt';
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

  Future<void> _openGoogleMaps() async {
    Uri uri;
    if (_customerLatLng != null) {
      uri = Uri.parse(
        'https://www.google.com/maps/dir/?api=1&destination=${_customerLatLng!.latitude},${_customerLatLng!.longitude}&travelmode=driving',
      );
    } else {
      final q = Uri.encodeComponent('${_task.namaCustomer} ${_task.alamatCustomer} ${_task.kotaCustomer}');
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
    final msg = Uri.encodeComponent('Halo ${_task.namaCustomer}, saya dari tim Sales Loewix sedang menuju lokasi kunjungan.');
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
    // Sinkronkan status terbaru dari SalesProvider setelah kembali dari Clock In / Clock Out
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
        desiredAccuracy: LocationAccuracy.high,
      ).timeout(const Duration(seconds: 7));
      if (mounted) _applyNewPosition(pos);
    } catch (_) {}
    await _fetchRoadRoute(force: true);
    _fitBothPoints(force: true);
  }

  // ── Custom 3D Motor Marker Widget ───────────────────────
  Widget _build3DMotorMarker() {
    final isMoving = _speedKmh >= 3.0;
    final accentColor = isMoving ? AppColors.primary : const Color(0xFF10B981);
    final labelText = isMoving
        ? 'Anda • ${_speedKmh.round()} km/j'
        : 'Anda';

    return SizedBox(
      width: 96,
      height: 102,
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
                    width: 34 + (v1 * 48),
                    height: 34 + (v1 * 48),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accentColor.withOpacity((1.0 - v1) * 0.22),
                      border: Border.all(
                        color: accentColor.withOpacity((1.0 - v1) * 0.55),
                        width: 1.8,
                      ),
                    ),
                  ),
                  Container(
                    width: 34 + (v2 * 48),
                    height: 34 + (v2 * 48),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: accentColor.withOpacity((1.0 - v2) * 0.35),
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

          // Rotating Headlight Cone + Studio 3D Maxi-Scooter Sprite
          AnimatedRotation(
            turns: _headingDeg / 360.0,
            duration: const Duration(milliseconds: 520),
            curve: Curves.easeOutCubic,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                CustomPaint(
                  size: const Size(86, 92),
                  painter: _HeadlightConePainter(accentColor: accentColor),
                ),
                Image.asset(
                  'assets/images/sales_motor_3d.png',
                  width: 58,
                  height: 58,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.high,
                ),
              ],
            ),
          ),

          // Upright Dark-Navy Glass Pill Label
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
        // Floating White Callout Card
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
                style: S.micro(AppColors.navy).copyWith(fontWeight: FontWeight.w800),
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
        // 3D Glossy Pin Head + Pointer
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
            _task.selesai
                ? Icons.check_rounded
                : Icons.storefront_rounded,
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

  // ── Active Step Index (0..3) ────────────────────────────
  int get _activeStepIndex {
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
      ctaLabel = 'Lihat Detail & Laporan';
      ctaGrad = const [Color(0xFF0F172A), Color(0xFF1E3A8A)];
      ctaIcon = Icons.assignment_turned_in_rounded;
    } else if (t.sedangBerjalan) {
      final ci = _formatTimeOnly(t.ciAt);
      statusColor = AppColors.warning;
      statusTitle = ci.isNotEmpty ? 'Sedang Visit (IN $ci)' : 'Sedang Visit';
      statusChipText = 'VISIT AKTIF';
      ctaLabel = 'Buka Detail & Clock Out';
      ctaGrad = const [Color(0xFF059669), Color(0xFF0D9488)];
      ctaIcon = Icons.logout_rounded;
    } else if (_isInsideGeofence) {
      statusColor = AppColors.success;
      statusTitle = 'Tiba di Lokasi Toko';
      statusChipText = 'SIAP CLOCK IN';
      ctaLabel = 'Buka Detail & Clock In';
      ctaGrad = const [Color(0xFF1D4ED8), Color(0xFF2563EB)];
      ctaIcon = Icons.login_rounded;
    } else {
      statusColor = AppColors.primary;
      statusTitle = 'Jadwal Siap Kunjungan';
      statusChipText = 'KUNJUNGAN';
      ctaLabel = 'Buka Detail & Aksi Kunjungan';
      ctaGrad = const [Color(0xFF1D4ED8), Color(0xFF2563EB)];
      ctaIcon = Icons.touch_app_rounded;
    }

    final routeLinePoints = _roadPoints.isNotEmpty
        ? _roadPoints
        : (_userLatLng != null && _customerLatLng != null
            ? [_userLatLng!, _customerLatLng!]
            : <LatLng>[]);

    final directDist = _directDistanceMeters;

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
                    _userLatLng ??
                    const LatLng(-6.2088, 106.8456),
                initialZoom: 14.5,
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
                        strokeWidth: 9.5,
                        color: AppColors.primary.withOpacity(0.24),
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                      Polyline(
                        points: routeLinePoints,
                        strokeWidth: 4.8,
                        color: AppColors.primary,
                        borderColor: Colors.white,
                        borderStrokeWidth: 1.5,
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                    ],
                  ),

                // Destination Store Pin + Studio 3D Sales Motorcycle Marker
                MarkerLayer(
                  markers: [
                    if (_customerLatLng != null)
                      Marker(
                        point: _customerLatLng!,
                        width: 170,
                        height: 98,
                        alignment: Alignment.topCenter,
                        child: _buildCustomerPinMarker(),
                      ),
                    if (_userLatLng != null)
                      Marker(
                        point: _userLatLng!,
                        width: 96,
                        height: 102,
                        alignment: Alignment.center,
                        child: _build3DMotorMarker(),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // ═══════════════════════════════════════════════════
          // 2. FLOATING TOP GLASS HEADER PILL
          // ═══════════════════════════════════════════════════
          Positioned(
            top: topPad + 10,
            left: 14,
            right: 14,
            child: Column(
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
                        icon: Icons.navigation_rounded,
                        size: 18,
                        bg: AppColors.primarySoft,
                        fg: AppColors.primary,
                        onTap: _openGoogleMaps,
                      ),
                    ],
                  ),
                ),

                // Live Telemetry Capsule (Distance, ETA, Geofence status)
                if (_formattedRouteEta.isNotEmpty || _isGeocoding) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 5),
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
            ),
          ),

          // ═══════════════════════════════════════════════════
          // 3. FLOATING RIGHT MAP CONTROLS (SATELIT, FIT, GPS, TOKO)
          // ═══════════════════════════════════════════════════
          Positioned(
            right: 14,
            bottom: 315 + bottomPad,
            child: Column(
              children: [
                _FloatingMapFab(
                  icon: _isSatellite
                      ? Icons.map_rounded
                      : Icons.satellite_alt_rounded,
                  color: _isSatellite ? Colors.white : AppColors.navy,
                  bgColor: _isSatellite ? AppColors.primary : Colors.white,
                  tooltip: _isSatellite ? 'Mode Peta' : 'Mode Satelit',
                  onTap: () => setState(() => _isSatellite = !_isSatellite),
                ),
                const SizedBox(height: 8),
                _FloatingMapFab(
                  icon: Icons.fit_screen_rounded,
                  color: AppColors.navy,
                  tooltip: 'Lihat Rute Penuh',
                  onTap: () => _fitBothPoints(force: true),
                ),
                const SizedBox(height: 8),
                _FloatingMapFab(
                  icon: Icons.my_location_rounded,
                  color: AppColors.primary,
                  tooltip: 'Posisi Motor Saya',
                  onTap: () {
                    if (_userLatLng != null) {
                      _mapController.move(_userLatLng!, 16.5);
                    }
                  },
                ),
                const SizedBox(height: 8),
                _FloatingMapFab(
                  icon: Icons.location_on_rounded,
                  color: AppColors.error,
                  tooltip: 'Lokasi Toko Customer',
                  onTap: () {
                    if (_customerLatLng != null) {
                      _mapController.move(_customerLatLng!, 16.5);
                    }
                  },
                ),
              ],
            ),
          ),

          // ═══════════════════════════════════════════════════
          // 4. GOJEK-PRO CORPORATE BOTTOM SHEET CARD
          // ═══════════════════════════════════════════════════
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + bottomPad),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(26)),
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
                  // Drag handle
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
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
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

                  // Customer Mini Card with WhatsApp + Call Quick Buttons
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
                                      '${t.alamatCustomer}${t.kotaCustomer.isNotEmpty ? ', ${t.kotaCustomer}' : ''}',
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

                  // 4-Step Illuminated Progress Stepper
                  _VisitProgressStepper(activeStep: _activeStepIndex),
                  const SizedBox(height: 16),

                  // Big Vibrant Corporate CTA Button
                  GestureDetector(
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
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.18),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(ctaIcon, color: Colors.white, size: 18),
                          ),
                          const SizedBox(width: 12),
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
                            size: 24,
                          ),
                        ],
                      ),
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
    const sweep = 0.68; // radians (~39 deg)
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
          const Color(0xFFFFFBEB).withOpacity(0.68),
          accentColor.withOpacity(0.22),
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
