import 'dart:io';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../core/app_theme.dart';
import '../../service/api/ApiLink.dart';
import '../../service/provider/SalesProvider.dart';
import '../../service/tracking/LiveTrackingService.dart';
import '../task/TaskListPage.dart';
import '../rekap/RekapPage.dart';
import '../profile/ProfilePage.dart';
import '../../service/notification/NotificationService.dart';
import '../tiptok/TipTokHomePage.dart';
import '../../service/api/VersionChecker.dart';
import '../update/ForceUpdatePage.dart';

class HomePage extends StatefulWidget {
  static const routeName = '/home';
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int _navIdx = 0; // 0=Kunjungan, 1=TIP TOK, 2=Rekap, 3=Profil
  int _taskTab = 0; // 0=Hari Ini, 1=Akan Datang, 2=Semua

  bool _gpsEnabled = true;
  bool _locationAlwaysGranted = true;
  bool _batteryUnrestricted = true;
  bool _checkingGps = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _verifyVersion();

      final prov = context.read<SalesProvider>();
      prov.fetchTasks(filter: 'today');

      final salesId = prov.profile?.id.toString() ?? '';
      if (salesId.isNotEmpty && salesId != '0') {
        NotificationService().registerPeriodicCheck(salesId);
        await LiveTrackingService().startTracking(salesId);
      }
      await _checkTrackingReadiness();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _verifyVersion();
      LiveTrackingService().refreshNativeServiceIfNeeded();
      _checkTrackingReadiness();
    }
  }

  Future<void> _checkTrackingReadiness() async {
    if (_checkingGps) return;
    _checkingGps = true;
    try {
      final tracking = LiveTrackingService();
      final gpsOn = await tracking.isGpsServiceEnabled();
      final alwaysOk = await tracking.isLocationAlwaysGranted();
      final batteryOk = Platform.isAndroid
          ? await tracking.isIgnoringBatteryOptimizations()
          : true;

      if (mounted) {
        setState(() {
          _gpsEnabled = gpsOn;
          _locationAlwaysGranted = alwaysOk;
          _batteryUnrestricted = batteryOk;
        });
      }
    } catch (_) {
    } finally {
      _checkingGps = false;
    }
  }

  void _verifyVersion() {
    VersionChecker.check().then((vInfo) {
      if (!mounted) return;
      if (vInfo.status == UpdateStatus.updateRequired) {
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(
            builder: (_) => ForceUpdatePage(versionInfo: vInfo),
          ),
          (_) => false,
        );
      }
    });
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 11) return 'Selamat Pagi';
    if (h >= 11 && h < 15) return 'Selamat Siang';
    if (h >= 15 && h < 19) return 'Selamat Sore';
    return 'Selamat Malam';
  }

  Future<void> _handleGpsBannerTap() async {
    if (!_gpsEnabled) {
      await Geolocator.openLocationSettings();
      return;
    }
    if (!_locationAlwaysGranted) {
      await LiveTrackingService().promptLocationAlways(context);
      await _checkTrackingReadiness();
      return;
    }
    if (!_batteryUnrestricted) {
      await LiveTrackingService().requestIgnoreBatteryOptimizations();
      await _checkTrackingReadiness();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prov = context.watch<SalesProvider>();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: IndexedStack(
        index: _navIdx,
        children: [
          _KunjunganTab(
            taskTab: _taskTab,
            greeting: _greeting(),
            gpsEnabled: _gpsEnabled,
            locationAlwaysGranted: _locationAlwaysGranted,
            batteryUnrestricted: _batteryUnrestricted,
            onFixGps: _handleGpsBannerTap,
            onRefreshGpsStatus: _checkTrackingReadiness,
            onTaskTabChange: (i) {
              setState(() => _taskTab = i);
              final filters = ['today', 'upcoming', 'all'];
              prov.fetchTasks(filter: filters[i]);
            },
            onOpenTipTok: () => setState(() => _navIdx = 1),
          ),
          const TipTokHomePage(),
          const RekapPage(),
          const ProfilePage(),
        ],
      ),
      bottomNavigationBar: _BottomNavBar(
        currentIndex: _navIdx,
        onTap: (i) => setState(() => _navIdx = i),
      ),
    );
  }
}

// ── Bottom Navigation Bar (Corporate Clean) ──────────────
class _BottomNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;
  const _BottomNavBar({required this.currentIndex, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: const Border(top: BorderSide(color: AppColors.border, width: 1)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withOpacity(0.06),
            blurRadius: 14,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              _navItem(0, Icons.home_rounded, Icons.home_outlined, 'Kunjungan'),
              _navItem(1, Icons.inventory_2_rounded, Icons.inventory_2_outlined, 'TIP TOK'),
              _navItem(2, Icons.bar_chart_rounded, Icons.bar_chart_outlined, 'Rekap'),
              _navItem(3, Icons.person_rounded, Icons.person_outline_rounded, 'Profil'),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navItem(int idx, IconData activeIcon, IconData inactiveIcon, String label) {
    final active = currentIndex == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => onTap(idx),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
                decoration: BoxDecoration(
                  color: active ? AppColors.primarySoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  active ? activeIcon : inactiveIcon,
                  color: active ? AppColors.primary : AppColors.textMuted,
                  size: 22,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: active
                    ? S.label(AppColors.primary).copyWith(fontWeight: FontWeight.w700)
                    : S.label(AppColors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Kunjungan Tab ────────────────────────────────────────
class _KunjunganTab extends StatefulWidget {
  final int taskTab;
  final String greeting;
  final bool gpsEnabled;
  final bool locationAlwaysGranted;
  final bool batteryUnrestricted;
  final VoidCallback onFixGps;
  final Future<void> Function() onRefreshGpsStatus;
  final ValueChanged<int> onTaskTabChange;
  final VoidCallback? onOpenTipTok;

  const _KunjunganTab({
    required this.taskTab,
    required this.greeting,
    required this.gpsEnabled,
    required this.locationAlwaysGranted,
    required this.batteryUnrestricted,
    required this.onFixGps,
    required this.onRefreshGpsStatus,
    required this.onTaskTabChange,
    this.onOpenTipTok,
  });

  @override
  State<_KunjunganTab> createState() => _KunjunganTabState();
}

class _KunjunganTabState extends State<_KunjunganTab> {
  String? _activeFilter;

  @override
  Widget build(BuildContext context) {
    final prov = context.watch<SalesProvider>();
    final profile = prov.profile;
    final tasks = prov.tasks;

    final total = tasks.length;
    final berjalan = tasks.where((t) => t.sedangBerjalan).length;
    final selesai = tasks.where((t) => t.selesai).length;
    final belum = tasks.where((t) => !t.sudahClockIn).length;

    final filteredTasks = _activeFilter == null
        ? tasks
        : tasks.where((t) {
            switch (_activeFilter) {
              case 'berjalan':
                return t.sedangBerjalan;
              case 'selesai':
                return t.selesai;
              case 'belum':
                return !t.sudahClockIn;
              case 'total':
              default:
                return true;
            }
          }).toList();

    final needsGpsAttention = !widget.gpsEnabled ||
        !widget.locationAlwaysGranted ||
        !widget.batteryUnrestricted;
    final inWorkHours = LiveTrackingService.isWithinWorkingHoursWib();

    // Live GPS Pill Status
    Color gpsPillBg;
    Color gpsPillColor;
    String gpsPillLabel;
    if (!widget.gpsEnabled) {
      gpsPillBg = const Color(0x33EF4444);
      gpsPillColor = const Color(0xFFFCA5A5);
      gpsPillLabel = 'GPS Mati';
    } else if (needsGpsAttention) {
      gpsPillBg = const Color(0x33F59E0B);
      gpsPillColor = const Color(0xFFFDE68A);
      gpsPillLabel = 'GPS Terbatas';
    } else if (inWorkHours) {
      gpsPillBg = const Color(0x3310B981);
      gpsPillColor = const Color(0xFF6EE7B7);
      gpsPillLabel = 'GPS Aktif';
    } else {
      gpsPillBg = const Color(0x3394A3B8);
      gpsPillColor = const Color(0xFFCBD5E1);
      gpsPillLabel = 'GPS Standby';
    }

    final hasPhoto = profile?.foto != null && profile!.foto!.isNotEmpty;

    return Column(
      children: [
        // ── Corporate Navy → Royal Blue Header ──────────────
        Container(
          decoration: const BoxDecoration(
            gradient: AppColors.gradientHeader,
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
            boxShadow: [
              BoxShadow(
                color: Color(0x1F0F172A),
                blurRadius: 16,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Profile Avatar
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: Colors.white.withOpacity(0.35), width: 2),
                          color: const Color(0xFF1E3A8A),
                        ),
                        child: ClipOval(
                          child: hasPhoto
                              ? Image.network(
                                  '${Api.Url}/storage/profile/${profile.foto}',
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const Icon(
                                      Icons.person_rounded,
                                      color: Colors.white),
                                )
                              : Image.network(
                                  'https://ui-avatars.com/api/?name=${Uri.encodeComponent(profile?.nama ?? "Sales")}&background=1D4ED8&color=FFFFFF&bold=true',
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const Icon(
                                      Icons.person_rounded,
                                      color: Colors.white),
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),

                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${widget.greeting},',
                              style: S.caption(const Color(0xFFBFDBFE)),
                            ),
                            Text(
                              profile?.nama ?? '—',
                              style: S.h2(Colors.white),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                const Icon(Icons.calendar_today_outlined,
                                    size: 11, color: Color(0xFF93C5FD)),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    DateFormat('EEEE, dd MMM yyyy', 'id')
                                        .format(DateTime.now()),
                                    style: S.micro(const Color(0xFFCBD5E1))
                                        .copyWith(fontWeight: FontWeight.w500),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // Live GPS Status Pill
                      GestureDetector(
                        onTap: needsGpsAttention
                            ? widget.onFixGps
                            : () => widget.onRefreshGpsStatus(),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: gpsPillBg,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: gpsPillColor.withOpacity(0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: gpsPillColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                gpsPillLabel,
                                style: S.label(gpsPillColor)
                                    .copyWith(fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // ── Stat Cards (Tappable Filters) ──────────
                  Row(
                    children: [
                      _StatCard(
                        'Total',
                        total,
                        Icons.list_alt_rounded,
                        AppColors.primary,
                        isActive: _activeFilter == 'total',
                        onTap: () => setState(() => _activeFilter =
                            _activeFilter == 'total' ? null : 'total'),
                      ),
                      const SizedBox(width: 8),
                      _StatCard(
                        'Berjalan',
                        berjalan,
                        Icons.directions_walk_rounded,
                        AppColors.warning,
                        isActive: _activeFilter == 'berjalan',
                        onTap: () => setState(() => _activeFilter =
                            _activeFilter == 'berjalan' ? null : 'berjalan'),
                      ),
                      const SizedBox(width: 8),
                      _StatCard(
                        'Selesai',
                        selesai,
                        Icons.check_circle_rounded,
                        AppColors.success,
                        isActive: _activeFilter == 'selesai',
                        onTap: () => setState(() => _activeFilter =
                            _activeFilter == 'selesai' ? null : 'selesai'),
                      ),
                      const SizedBox(width: 8),
                      _StatCard(
                        'Belum',
                        belum,
                        Icons.schedule_rounded,
                        AppColors.pending,
                        isActive: _activeFilter == 'belum',
                        onTap: () => setState(() => _activeFilter =
                            _activeFilter == 'belum' ? null : 'belum'),
                      ),
                    ],
                  ).animate().fadeIn(duration: 350.ms),

                  if (widget.onOpenTipTok != null) ...[
                    const SizedBox(height: 12),
                    GestureDetector(
                      onTap: widget.onOpenTipTok,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Colors.white.withOpacity(0.16)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: AppColors.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(Icons.inventory_2_rounded,
                                  color: Colors.white, size: 16),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'TIP TOK (Titip Barang di Toko)',
                                    style: S.caption(Colors.white)
                                        .copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    'Input konsinyasi, audit sisa stok & klaim insentif',
                                    style: S.label(const Color(0xFFCBD5E1))
                                        .copyWith(fontWeight: FontWeight.w400),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded,
                                color: Color(0xFFBFDBFE), size: 20),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),

        // ── Smart GPS & Battery Permission Banner (1-Klik) ───
        if (needsGpsAttention)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: _GpsPermissionBanner(
              gpsEnabled: widget.gpsEnabled,
              locationAlwaysGranted: widget.locationAlwaysGranted,
              batteryUnrestricted: widget.batteryUnrestricted,
              onAction: widget.onFixGps,
            ),
          ).animate().fadeIn(duration: 250.ms),

        // ── Segmented Tab Bar ────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
          child: Container(
            height: 42,
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                _TabBtn('Hari Ini', 0, widget.taskTab, widget.onTaskTabChange),
                _TabBtn('Akan Datang', 1, widget.taskTab, widget.onTaskTabChange),
                _TabBtn('Semua', 2, widget.taskTab, widget.onTaskTabChange),
              ],
            ),
          ),
        ),

        // ── Active Filter Chip ───────────────────────────────
        if (_activeFilter != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => setState(() => _activeFilter = null),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(16),
                    border:
                        Border.all(color: AppColors.primary.withOpacity(0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.filter_alt_rounded,
                          size: 13, color: AppColors.primary),
                      const SizedBox(width: 4),
                      Text(
                        'Filter: ${_activeFilter![0].toUpperCase()}${_activeFilter!.substring(1)}',
                        style: S.micro(AppColors.primary),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.close_rounded,
                          size: 13, color: AppColors.primary),
                    ],
                  ),
                ),
              ),
            ),
          ),

        // ── Task List ────────────────────────────────────────
        Expanded(
          child: prov.isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: AppColors.primary))
              : filteredTasks.isEmpty
                  ? _EmptyKunjungan(
                      onRefresh: () => prov.fetchTasks(
                          filter: ['today', 'upcoming', 'all'][widget.taskTab]),
                    )
                  : RefreshIndicator(
                      onRefresh: () async {
                        await widget.onRefreshGpsStatus();
                        await prov.fetchTasks(
                            filter:
                                ['today', 'upcoming', 'all'][widget.taskTab]);
                      },
                      color: AppColors.primary,
                      backgroundColor: AppColors.card,
                      child: TaskListPage(tasks: filteredTasks),
                    ),
        ),
      ],
    );
  }
}

// ── GPS & Battery Permission Banner ──────────────────────
class _GpsPermissionBanner extends StatelessWidget {
  final bool gpsEnabled;
  final bool locationAlwaysGranted;
  final bool batteryUnrestricted;
  final VoidCallback onAction;

  const _GpsPermissionBanner({
    required this.gpsEnabled,
    required this.locationAlwaysGranted,
    required this.batteryUnrestricted,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final bool isError = !gpsEnabled;
    final Color bg = isError ? AppColors.errorBg : AppColors.warningBg;
    final Color border = isError
        ? AppColors.error.withOpacity(0.35)
        : AppColors.warning.withOpacity(0.4);
    final Color accent = isError ? AppColors.error : AppColors.warning;

    String title;
    String subtitle;
    String btnLabel;
    IconData icon;

    if (!gpsEnabled) {
      title = 'GPS Perangkat Nonaktif';
      subtitle = 'Nyalakan GPS agar absensi & live tracking tetap berjalan.';
      btnLabel = 'Nyalakan';
      icon = Icons.location_off_rounded;
    } else if (!locationAlwaysGranted) {
      title = 'Izin Lokasi "Sepanjang Waktu" Belum Aktif';
      subtitle = 'Wajib agar pelacakan GPS tetap aktif saat layar mati.';
      btnLabel = 'Atur';
      icon = Icons.my_location_rounded;
    } else {
      title = 'Optimasi Baterai Masih Membatasi App';
      subtitle = 'Pilih "Tanpa Batasan" agar GPS tidak mati di background.';
      btnLabel = 'Bebaskan';
      icon = Icons.battery_alert_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withOpacity(0.14),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, color: accent, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: S.caption(AppColors.textPrimary)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  subtitle,
                  style: S.label(AppColors.textSecondary)
                      .copyWith(fontWeight: FontWeight.w400),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: onAction,
            style: ElevatedButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              minimumSize: const Size(0, 32),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: Text(btnLabel,
                style: S.label(Colors.white)
                    .copyWith(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

// ── Stat Card ────────────────────────────────────────────
class _StatCard extends StatelessWidget {
  final String label;
  final int value;
  final IconData icon;
  final Color color;
  final bool isActive;
  final VoidCallback? onTap;
  const _StatCard(
    this.label,
    this.value,
    this.icon,
    this.color, {
    this.isActive = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
          decoration: BoxDecoration(
            color: isActive ? AppColors.primarySoft : AppColors.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: isActive ? color : Colors.white.withOpacity(0.18),
              width: isActive ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.08),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 15),
              ),
              const SizedBox(height: 6),
              Text(
                '$value',
                style: S.h2(isActive ? color : AppColors.textPrimary),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 1),
              Text(
                label,
                style: S.label(isActive ? color : AppColors.textSecondary)
                    .copyWith(fontSize: 10),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Tab Button ───────────────────────────────────────────
class _TabBtn extends StatelessWidget {
  final String label;
  final int idx;
  final int current;
  final ValueChanged<int> onTap;
  const _TabBtn(this.label, this.idx, this.current, this.onTap);

  @override
  Widget build(BuildContext context) {
    final active = current == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => onTap(idx),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: active ? AppColors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Center(
            child: Text(
              label,
              style: active
                  ? S.btnSm(Colors.white).copyWith(fontWeight: FontWeight.w700)
                  : S.btnSm(AppColors.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Empty Kunjungan ──────────────────────────────────────
class _EmptyKunjungan extends StatelessWidget {
  final VoidCallback onRefresh;
  const _EmptyKunjungan({required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: AppColors.surface,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.event_available_outlined,
                size: 32, color: AppColors.textMuted),
          ),
          const SizedBox(height: 14),
          Text('Tidak ada kunjungan', style: S.h3(AppColors.textSecondary)),
          const SizedBox(height: 4),
          Text('Tarik ke bawah untuk refresh data', style: S.caption()),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Refresh'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primary,
              side: BorderSide(color: AppColors.primary.withOpacity(0.4)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );
  }
}
