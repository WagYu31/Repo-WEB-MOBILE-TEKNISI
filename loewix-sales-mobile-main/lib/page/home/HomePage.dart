import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../core/app_theme.dart';
import '../../service/provider/SalesProvider.dart';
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
  int _navIdx  = 0; // 0=Kunjungan, 1=TIP TOK, 2=Rekap, 3=Profil
  int _taskTab = 0; // 0=Hari Ini, 1=Semua

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _verifyVersion();

      final prov = context.read<SalesProvider>();
      prov.fetchTasks(filter: 'today');
      // Register background notification check
      final salesId = prov.profile?.id?.toString() ?? '';
      if (salesId.isNotEmpty) {
        NotificationService().registerPeriodicCheck(salesId);
      }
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
    if (h >= 5  && h < 11) return 'Selamat Pagi';
    if (h >= 11 && h < 15) return 'Selamat Siang';
    if (h >= 15 && h < 19) return 'Selamat Sore';
    return 'Selamat Malam';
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

// ── Bottom Navigation Bar ────────────────────────────────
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
            color: Colors.black.withOpacity(0.4),
            blurRadius: 20, offset: const Offset(0, -4),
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
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                decoration: BoxDecoration(
                  color: active ? AppColors.primary.withOpacity(0.15) : Colors.transparent,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(
                  active ? activeIcon : inactiveIcon,
                  color: active ? AppColors.primaryLight : AppColors.textMuted,
                  size: 24,
                ),
              ),
              const SizedBox(height: 2),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 200),
                style: active
                    ? S.label(AppColors.primaryLight)
                    : S.label(AppColors.textMuted),
                child: Text(label),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Kunjungan Tab ────────────────────────────────────────────────
class _KunjunganTab extends StatefulWidget {
  final int taskTab;
  final String greeting;
  final ValueChanged<int> onTaskTabChange;
  final VoidCallback? onOpenTipTok;
  const _KunjunganTab({
    required this.taskTab,
    required this.greeting,
    required this.onTaskTabChange,
    this.onOpenTipTok,
  });

  @override
  State<_KunjunganTab> createState() => _KunjunganTabState();
}

class _KunjunganTabState extends State<_KunjunganTab> {
  // null = no filter (show all), 'total', 'berjalan', 'selesai', 'belum'
  String? _activeFilter;

  @override
  Widget build(BuildContext context) {
    final prov    = context.watch<SalesProvider>();
    final profile = prov.profile;
    final tasks   = prov.tasks;

    final total    = tasks.length;
    final berjalan = tasks.where((t) => t.sedangBerjalan).length;
    final selesai  = tasks.where((t) => t.selesai).length;
    final belum    = tasks.where((t) => !t.sudahClockIn).length;

    // Apply client-side filter based on active stat card
    final filteredTasks = _activeFilter == null
        ? tasks
        : tasks.where((t) {
            switch (_activeFilter) {
              case 'berjalan': return t.sedangBerjalan;
              case 'selesai':  return t.selesai;
              case 'belum':    return !t.sudahClockIn;
              case 'total':
              default:         return true;
            }
          }).toList();

    return Column(
      children: [
        // ── Rounded Premium Header ──────────────────────────
        Container(
          decoration: BoxDecoration(
            gradient: AppColors.gradientHeader,
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Circular Profile Avatar
                      Container(
                        width: 46, height: 46,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.primary, width: 2),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withOpacity(0.15),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: ClipOval(
                          child: Image.network(
                            'https://ui-avatars.com/api/?name=${Uri.encodeComponent(profile?.nama ?? "User")}&background=FEF9C3&color=CA8A04&bold=true',
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const Icon(Icons.person, color: AppColors.primary),
                          ),
                        ),
                      ).animate(delay: 50.ms).fadeIn(duration: 400.ms),
                      const SizedBox(width: 12),

                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text('${widget.greeting},',
                                style: S.caption(AppColors.textSecondary))
                                .animate().fadeIn(duration: 500.ms),
                            Text(
                              profile?.nama ?? '—',
                              style: S.h2(AppColors.textPrimary).copyWith(fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ).animate(delay: 100.ms).fadeIn(duration: 500.ms),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                const Icon(Icons.calendar_today_outlined,
                                    size: 11, color: AppColors.textMuted),
                                const SizedBox(width: 4),
                                Text(
                                  DateFormat('EEEE, dd MMMM yyyy', 'id')
                                      .format(DateTime.now()),
                                  style: S.caption(AppColors.textMuted),
                                ),
                              ],
                            ).animate(delay: 150.ms).fadeIn(duration: 500.ms),
                          ],
                        ),
                      ),

                      // Notification icon
                      Container(
                        width: 42, height: 42,
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.border),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.03),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const Icon(Icons.notifications_none_rounded,
                            color: AppColors.textSecondary, size: 20),
                      ).animate(delay: 200.ms).fadeIn(duration: 400.ms),
                    ],
                  ),
                  const SizedBox(height: 22),

                  // ── Stat Cards (Tappable Filters) ───────────────────
                  Row(
                    children: [
                      _StatCard('Total', total, Icons.list_alt_rounded, AppColors.primary,
                        isActive: _activeFilter == 'total',
                        onTap: () => setState(() => _activeFilter = _activeFilter == 'total' ? null : 'total'),
                      ),
                      const SizedBox(width: 10),
                      _StatCard('Berjalan', berjalan, Icons.directions_walk, AppColors.warning,
                        isActive: _activeFilter == 'berjalan',
                        onTap: () => setState(() => _activeFilter = _activeFilter == 'berjalan' ? null : 'berjalan'),
                      ),
                      const SizedBox(width: 10),
                      _StatCard('Selesai', selesai, Icons.check_circle_rounded, AppColors.success,
                        isActive: _activeFilter == 'selesai',
                        onTap: () => setState(() => _activeFilter = _activeFilter == 'selesai' ? null : 'selesai'),
                      ),
                      const SizedBox(width: 10),
                      _StatCard('Belum', belum, Icons.schedule_rounded, AppColors.pending,
                        isActive: _activeFilter == 'belum',
                        onTap: () => setState(() => _activeFilter = _activeFilter == 'belum' ? null : 'belum'),
                      ),
                    ],
                  ).animate(delay: 250.ms).fadeIn(duration: 500.ms).slideY(begin: 0.15, end: 0),

                  if (widget.onOpenTipTok != null) ...[
                    const SizedBox(height: 14),
                    GestureDetector(
                      onTap: widget.onOpenTipTok,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.04),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E293B),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(Icons.inventory_2_rounded, color: Color(0xFF38BDF8), size: 18),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('TIP TOK (Titip Barang di Toko)', style: S.caption(Colors.white).copyWith(fontWeight: FontWeight.w700)),
                                  Text('Input konsinyasi, audit sisa stok & klaim insentif', style: S.caption(const Color(0xFF94A3B8)).copyWith(fontSize: 10)),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded, color: Color(0xFF94A3B8), size: 20),
                          ],
                        ),
                      ),
                    ).animate(delay: 300.ms).fadeIn(duration: 500.ms),
                  ],
                ],
              ),
            ),
          ),
        ),

        // ── Tab Bar ────────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Container(
            height: 44,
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
        ).animate(delay: 350.ms).fadeIn(duration: 400.ms),

        // ── Active Filter Indicator ────────────────────────────
        if (_activeFilter != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: GestureDetector(
              onTap: () => setState(() => _activeFilter = null),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.primary.withOpacity(0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.filter_alt_rounded, size: 14, color: AppColors.primary),
                    const SizedBox(width: 4),
                    Text(
                      'Filter: ${_activeFilter![0].toUpperCase()}${_activeFilter!.substring(1)}',
                      style: S.caption(AppColors.primary).copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.close_rounded, size: 14, color: AppColors.primary),
                  ],
                ),
              ),
            ),
          ).animate().fadeIn(duration: 200.ms),

        // ── Task List ───────────────────────────────────────────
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
                      onRefresh: () => prov.fetchTasks(
                          filter: ['today', 'upcoming', 'all'][widget.taskTab]),
                      color: AppColors.primary,
                      backgroundColor: AppColors.card,
                      child: TaskListPage(tasks: filteredTasks),
                    ),
        ),
      ],
    );
  }
}

// ── Animated Stat Card (Tappable Filter) ─────────────────────
class _StatCard extends StatelessWidget {
  final String label;
  final int value;
  final IconData icon;
  final Color color;
  final bool isActive;
  final VoidCallback? onTap;
  const _StatCard(this.label, this.value, this.icon, this.color, {
    this.isActive = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          decoration: BoxDecoration(
            color: isActive ? color.withOpacity(0.08) : AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isActive ? color : AppColors.border,
              width: isActive ? 2 : 1,
            ),
            boxShadow: isActive
                ? [
                    BoxShadow(
                      color: color.withOpacity(0.15),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.02),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: AnimatedScale(
            scale: isActive ? 1.03 : 1.0,
            duration: const Duration(milliseconds: 200),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: color.withOpacity(isActive ? 0.2 : 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, color: color, size: 16),
                ),
                const SizedBox(height: 8),
                TweenAnimationBuilder<int>(
                  tween: IntTween(begin: 0, end: value),
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.easeOut,
                  builder: (_, v, __) => Text(
                    '$v',
                    style: S.h2(isActive ? color : AppColors.textPrimary)
                        .copyWith(fontWeight: FontWeight.w700),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: S.label(isActive ? color : AppColors.textSecondary)
                      .copyWith(fontWeight: isActive ? FontWeight.w700 : FontWeight.w500),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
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
          duration: const Duration(milliseconds: 200),
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: active ? AppColors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            boxShadow: active
                ? [BoxShadow(
                    color: AppColors.primary.withOpacity(0.2),
                    blurRadius: 6, offset: const Offset(0, 2))]
                : [],
          ),
          child: Center(
            child: Text(label,
                style: active
                    ? S.btnSm(AppColors.textPrimary).copyWith(fontWeight: FontWeight.w700)
                    : S.btnSm(AppColors.textSecondary)),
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
            width: 80, height: 80,
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.event_available_outlined,
                size: 36, color: AppColors.textMuted),
          ),
          const SizedBox(height: 16),
          Text('Tidak ada kunjungan', style: S.h3(AppColors.textSecondary)),
          const SizedBox(height: 6),
          Text('Tarik ke bawah untuk refresh', style: S.caption()),
          const SizedBox(height: 24),
          GestureDetector(
            onTap: onRefresh,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.12),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.primary.withOpacity(0.3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.refresh_rounded,
                      color: AppColors.primaryLight, size: 16),
                  const SizedBox(width: 6),
                  Text('Refresh', style: S.btnSm(AppColors.primaryLight)),
                ],
              ),
            ),
          ),
        ],
      ),
    ).animate().fadeIn(duration: 500.ms);
  }
}
