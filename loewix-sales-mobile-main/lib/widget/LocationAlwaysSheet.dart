import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import '../core/app_theme.dart';

class LocationAlwaysSheet extends StatelessWidget {
  const LocationAlwaysSheet({super.key});

  static Future<bool> show(BuildContext context) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withOpacity(0.6),
      builder: (ctx) => const LocationAlwaysSheet(),
    );
    return result ?? false;
  }

  Future<void> _handleConfigure(BuildContext context) async {
    if (context.mounted) {
      Navigator.of(context).pop(true);
    }
    try {
      final opened = await openAppSettings();
      if (!opened) {
        await Geolocator.openAppSettings();
      }
    } catch (_) {
      try {
        await Geolocator.openAppSettings();
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0x260F172A),
            blurRadius: 24,
            offset: Offset(0, -6),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(22, 14, 22, bottomInset + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 42,
            height: 4,
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              color: AppColors.borderLight,
              borderRadius: BorderRadius.circular(3),
            ),
          ),

          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              gradient: AppColors.gradientHeader,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withOpacity(0.3),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: const Center(
              child: Icon(
                Icons.my_location_rounded,
                color: Colors.white,
                size: 32,
              ),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            'Aktifkan Lokasi "Sepanjang Waktu"',
            textAlign: TextAlign.center,
            style: S.h2(AppColors.textPrimary),
          ),
          const SizedBox(height: 8),

          Text(
            'Agar absensi kunjungan toko, pencatatan rute harian, dan status GPS Sales tetap aktif otomatis (06:00–20:00 WIB) meski layar HP dimatikan.',
            textAlign: TextAlign.center,
            style: S.bodySm(AppColors.textSecondary),
          ),
          const SizedBox(height: 16),

          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.checklist_rounded,
                        size: 17, color: AppColors.primary),
                    const SizedBox(width: 8),
                    Text(
                      'Langkah Pengaturan:',
                      style: S.bodySm(AppColors.textPrimary)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _buildStep(1, 'Ketuk "Buka Setelan HP Sekarang" di bawah'),
                _buildStep(2, 'Pilih menu "Izin" (Permissions) ➔ "Lokasi"'),
                _buildStep(
                    3, 'Pilih "Izinkan sepanjang waktu" (Allow all the time)'),
                _buildStep(
                    4, 'Baterai: pilih "Tanpa Batasan" (Unrestricted) agar tidak mati otomatis'),
              ],
            ),
          ),
          const SizedBox(height: 20),

          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton.icon(
              onPressed: () => _handleConfigure(context),
              icon: const Icon(Icons.settings_suggest_rounded, size: 20),
              label: Text('Buka Setelan HP Sekarang', style: S.btn()),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),

          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('Nanti Saja', style: S.bodySm(AppColors.textMuted)),
          ),
        ],
      ),
    );
  }

  Widget _buildStep(int number, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.primary.withOpacity(0.25)),
            ),
            child: Center(
              child: Text(
                '$number',
                style: S.label(AppColors.primary)
                    .copyWith(fontWeight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: S.caption(AppColors.textPrimary).copyWith(height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
