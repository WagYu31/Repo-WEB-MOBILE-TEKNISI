import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:slide_to_act/slide_to_act.dart';
import 'package:quickalert/quickalert.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geocoding/geocoding.dart';
import 'package:video_compress/video_compress.dart';
import '../../core/app_theme.dart';
import '../../service/model/SalesModel.dart';
import '../../service/provider/SalesProvider.dart';
import '../../service/api/ApiLink.dart';
import '../tiptok/CreatePenitipanPage.dart';

class TaskDetailPage extends StatefulWidget {
  final VisitTask task;
  const TaskDetailPage({super.key, required this.task});
  @override
  State<TaskDetailPage> createState() => _TaskDetailPageState();
}

class _TaskDetailPageState extends State<TaskDetailPage> {
  late VisitTask _task;
  bool _gpsLoading = false;
  final _catatanCtrl = TextEditingController();
  final _namaClientCtrl = TextEditingController();
  final _nomerClientCtrl = TextEditingController();
  final _namaCustomerCtrl = TextEditingController();
  final _telpCustomerCtrl = TextEditingController();
  final _noInvoiceCtrl = TextEditingController();
  final GlobalKey<SlideActionState> _slideKeyCI = GlobalKey();
  final GlobalKey<SlideActionState> _slideKeyCO = GlobalKey();
  List<XFile> _capturedPhotos = [];
  final _picker = ImagePicker();

  LatLng? _customerLatLng;
  LatLng? _userLatLng;
  bool _isGeocoding = false;
  final MapController _mapController = MapController();

  @override
  void initState() {
    super.initState();
    _task = widget.task;
    _initCustomerLocation();
    _initUserLocation();
  }

  void _initCustomerLocation() {
    final lat = double.tryParse(_task.latKegiatan ?? '') ??
        double.tryParse(_task.latCustomer ?? '');
    final lon = double.tryParse(_task.lonKegiatan ?? '') ??
        double.tryParse(_task.lonCustomer ?? '');
    if (lat != null && lon != null && lat.abs() > 0.001 && lon.abs() > 0.001) {
      _customerLatLng = LatLng(lat, lon);
      return;
    }
    _geocodeAddress();
  }

  Future<void> _initUserLocation() async {
    try {
      final lastPos = await Geolocator.getLastKnownPosition();
      if (lastPos != null) {
        setState(() {
          _userLatLng = LatLng(lastPos.latitude, lastPos.longitude);
        });
      }
      final freshPos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      setState(() {
        _userLatLng = LatLng(freshPos.latitude, freshPos.longitude);
      });
    } catch (_) {}
  }

  Future<void> _geocodeAddress() async {
    if (widget.task.alamatCustomer.isEmpty) return;
    setState(() => _isGeocoding = true);
    try {
      final query = "${widget.task.alamatCustomer}, ${widget.task.kotaCustomer}";
      final locations = await locationFromAddress(query);
      if (locations.isNotEmpty) {
        setState(() {
          _customerLatLng = LatLng(locations.first.latitude, locations.first.longitude);
          _isGeocoding = false;
        });
        _mapController.move(_customerLatLng!, 15.0);
      }
    } catch (e) {
      debugPrint("Geocoding failed: $e");
      // Fallback: try with only customer name and city
      try {
        final query = "${widget.task.namaCustomer}, ${widget.task.kotaCustomer}";
        final locations = await locationFromAddress(query);
        if (locations.isNotEmpty) {
          setState(() {
            _customerLatLng = LatLng(locations.first.latitude, locations.first.longitude);
            _isGeocoding = false;
          });
          _mapController.move(_customerLatLng!, 15.0);
        }
      } catch (_) {
        setState(() => _isGeocoding = false);
      }
    }
  }

  @override
  void dispose() {
    _catatanCtrl.dispose();
    _namaClientCtrl.dispose();
    _nomerClientCtrl.dispose();
    super.dispose();
  }

  // ── GPS ─────────────────────────────────────────────────
  Future<Position?> _getPosition() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _showError('GPS tidak aktif. Aktifkan lokasi perangkat.');
      return null;
    }
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied) {
        _showError('Izin lokasi ditolak.');
        return null;
      }
    }
    if (perm == LocationPermission.deniedForever) {
      _showError('Izin lokasi diblokir. Aktifkan di Pengaturan.');
      return null;
    }
    setState(() => _gpsLoading = true);
    try {
      final pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high);
      setState(() => _gpsLoading = false);
      return pos;
    } catch (e) {
      setState(() => _gpsLoading = false);
      _showError('Gagal mendapatkan lokasi: $e');
      return null;
    }
  }

  // ── Geofence check ─────────────────────────────────────
  /// Returns null if OK, error message if out of geofence.
  String? _checkGeofence(Position pos) {
    // Prioritas: koordinat kegiatan, fallback ke koordinat customer
    final targetLat = double.tryParse(_task.latKegiatan ?? '') ??
                      double.tryParse(_task.latCustomer ?? '');
    final targetLon = double.tryParse(_task.lonKegiatan ?? '') ??
                      double.tryParse(_task.lonCustomer ?? '');
    if (targetLat == null || targetLon == null) return null; // no geofence set

    final distance = Geolocator.distanceBetween(
      pos.latitude, pos.longitude, targetLat, targetLon,
    );
    final maxRadius = _task.radGeofence.toDouble();
    if (distance <= maxRadius) return null; // within geofence

    return 'Anda berada ${distance.toStringAsFixed(0)}m dari lokasi tujuan.\n'
           'Jarak maksimal: ${maxRadius.toStringAsFixed(0)}m.\n'
           'Pastikan Anda berada di lokasi customer.';
  }

  // ── Clock In ────────────────────────────────────────────
  Future<void> _doClockIn() async {
    final pos = await _getPosition();
    if (pos == null) { _slideKeyCI.currentState?.reset(); return; }

    // Validasi geofence
    final geoError = _checkGeofence(pos);
    if (geoError != null) {
      _slideKeyCI.currentState?.reset();
      QuickAlert.show(
        context: context,
        type: QuickAlertType.warning,
        title: 'Di Luar Jangkauan',
        text: geoError,
        confirmBtnColor: AppColors.warning,
      );
      return;
    }
    try {
      final salesProv = context.read<SalesProvider>();
      final msg = await salesProv.doClockIn(
        kegiatanId: _task.kegiatanId,
        lat: pos.latitude.toString(),
        lon: pos.longitude.toString(),
        isMock: pos.isMocked,
      );
      if (!mounted) return;

      final sync = salesProv.lastAbsensiSync;
      if (sync != null && sync['must_checkin_office'] == true) {
        await _showSalesOfficeWarningDialog(
          title: (sync['warning_title'] ?? 'Batas Absen Pagi Terlewat!').toString(),
          badgeText: '🔒 Absen Masuk Lapangan Terkunci (> ${sync['check_in_limit'] ?? '09:30'} WIB)',
          message: (sync['warning_message'] ??
                  'Kunjungan dimulai lewat batas absen pagi. Pastikan Anda sudah melakukan Absen Masuk di kantor.')
              .toString(),
          onConfirm: () {
            if (mounted) Navigator.pop(context);
          },
        );
        return;
      }

      final String extraNote = (sync != null && sync['synced'] == true)
          ? '\n\n✅ Absen Masuk (${sync['jam'] ?? ''} WIB) tercatat otomatis.'
          : '';
      QuickAlert.show(
        context: context,
        type: QuickAlertType.success,
        title: 'Clock In Berhasil!',
        text: '$msg$extraNote',
        confirmBtnColor: AppColors.primary,
        onConfirmBtnTap: () {
          Navigator.pop(context);
          Navigator.pop(context);
        },
      );
    } catch (e) {
      if (!mounted) return;
      _slideKeyCI.currentState?.reset();
      QuickAlert.show(
        context: context,
        type: QuickAlertType.error,
        title: 'Gagal Clock In',
        text: e.toString().replaceAll('Exception: ', ''),
        confirmBtnColor: AppColors.error,
      );
    }
  }

  // ── Clock Out ───────────────────────────────────────────
  Future<void> _doClockOut() async {
    final result = await _showCatatanSheet();
    if (result == null) { _slideKeyCO.currentState?.reset(); return; }

    final Map<String, dynamic> parsedResult = jsonDecode(result);
    final catatan = parsedResult['catatan'] as String;
    final namaClient = parsedResult['nama_client'] as String;
    final nomerClient = parsedResult['nomer_client'] as String;
    final namaCustomer = parsedResult['nama_customer'] as String;
    final telpCustomer = parsedResult['telp_customer'] as String;
    final tipeProspek = parsedResult['tipe_prospek'] as String;
    final noInvoice = parsedResult['no_invoice'] as String;

    final pos = await _getPosition();
    if (pos == null) { _slideKeyCO.currentState?.reset(); return; }

    // Validasi geofence
    final geoError = _checkGeofence(pos);
    if (geoError != null) {
      _slideKeyCO.currentState?.reset();
      QuickAlert.show(
        context: context,
        type: QuickAlertType.warning,
        title: 'Di Luar Jangkauan',
        text: geoError,
        confirmBtnColor: AppColors.warning,
      );
      return;
    }

    // Show loading overlay
    QuickAlert.show(
      context: context,
      type: QuickAlertType.loading,
      title: 'Menyimpan Laporan',
      text: 'Sedang mengunggah catatan dan dokumentasi...',
      barrierDismissible: false,
    );

    try {
      // Encode images/videos to base64 (compress videos first)
      List<String> base64Images = [];
      for (var f in _capturedPhotos) {
        final path = f.path.toLowerCase();
        final isVideo = path.endsWith('.mp4') || path.endsWith('.mov') || path.endsWith('.3gp') || path.endsWith('.avi') || path.endsWith('.webm');
        
        if (isVideo) {
          // Compress video before encoding
          try {
            final info = await VideoCompress.compressVideo(
              f.path,
              quality: VideoQuality.MediumQuality,
              deleteOrigin: false,
            );
            if (info != null && info.file != null) {
              final bytes = await info.file!.readAsBytes();
              base64Images.add(base64Encode(bytes));
            } else {
              // Fallback: send original
              final bytes = await f.readAsBytes();
              base64Images.add(base64Encode(bytes));
            }
          } catch (_) {
            final bytes = await f.readAsBytes();
            base64Images.add(base64Encode(bytes));
          }
        } else {
          final bytes = await f.readAsBytes();
          base64Images.add(base64Encode(bytes));
        }
      }

      final salesProv = context.read<SalesProvider>();
      final msg = await salesProv.doClockOut(
        kegiatanId: _task.kegiatanId,
        lat: pos.latitude.toString(),
        lon: pos.longitude.toString(),
        catatan: catatan,
        namaClient: namaClient,
        nomerClient: nomerClient,
        telpCustomer: telpCustomer,
        namaCustomer: namaCustomer,
        tipeProspek: tipeProspek,
        noInvoice: noInvoice,
        isMock: pos.isMocked,
        base64Images: base64Images,
      );
      
      if (!mounted) return;
      Navigator.pop(context); // Close loading

      final sync = salesProv.lastAbsensiSync;
      final localLock = _buildSalesOfficeCheckoutLockInfo(useFinishedTime: false);
      final bool hasRemainingTask = sync != null && sync['reason'] == 'has_remaining_task_today';
      final bool mustReturnOffice = !hasRemainingTask &&
          ((sync != null && sync['must_return_office'] == true) ||
              (sync == null && localLock != null));

      if (mustReturnOffice) {
        final distTxt = sync != null && sync['distance_km'] != null
            ? '${sync['distance_km']} km'
            : (localLock?['distance_label'] ?? '< 15 km');
        final tierTxt = sync != null && sync['tier'] != null
            ? sync['tier'].toString()
            : (localLock?['tier'] ?? 'Dekat Kantor');
        final minTimeTxt = sync != null && sync['min_checkout_time'] != null
            ? '${sync['min_checkout_time']} WIB'
            : (localLock?['min_time'] ?? '17:30 WIB');
        final warnTitle = (sync != null && sync['warning_title'] != null)
            ? sync['warning_title'].toString()
            : 'Wajib Absen Pulang di Kantor!';
        final warnMsg = (sync != null && sync['warning_message'] != null)
            ? sync['warning_message'].toString()
            : 'Kunjungan berhasil diselesaikan, namun Absen Pulang BELUM tercatat karena lokasi masih $distTxt ($tierTxt) sebelum batas $minTimeTxt.\n\nSilakan kembali ke kantor untuk melakukan Absen Pulang.';

        await _showSalesOfficeWarningDialog(
          title: warnTitle,
          badgeText: '🔒 Absen Pulang Terkunci • $distTxt ($tierTxt)',
          message: warnMsg,
          onConfirm: () {
            if (mounted) Navigator.pop(context);
          },
        );
        return;
      }

      String extraNote = '';
      if (sync != null && sync['synced'] == true) {
        extraNote = '\n\n✅ Absen Pulang lapangan (${sync['jam'] ?? ''} WIB) tercatat otomatis!';
      } else if (hasRemainingTask) {
        extraNote = '\n\nℹ️ Absen Pulang belum dicatat karena Anda masih memiliki jadwal kunjungan berikutnya hari ini.';
      }

      QuickAlert.show(
        context: context,
        type: QuickAlertType.success,
        title: 'Kunjungan Selesai!',
        text: '$msg$extraNote',
        confirmBtnColor: AppColors.success,
        onConfirmBtnTap: () {
          Navigator.pop(context);
          Navigator.pop(context);
        },
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context); // Close loading
      _slideKeyCO.currentState?.reset();
      QuickAlert.show(
        context: context,
        type: QuickAlertType.error,
        title: 'Gagal Clock Out',
        text: e.toString().replaceAll('Exception: ', ''),
        confirmBtnColor: AppColors.error,
      );
    }
  }

  // ── Catatan + Foto Bottom Sheet ──────────────────────────
  Future<String?> _showCatatanSheet() {
    _catatanCtrl.clear();
    _namaClientCtrl.clear();
    _nomerClientCtrl.clear();
    _namaCustomerCtrl.clear();
    _telpCustomerCtrl.clear();
    _noInvoiceCtrl.clear();
    _capturedPhotos = [];
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardAlt,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _CatatanSheet(
        ctrl: _catatanCtrl,
        namaClientCtrl: _namaClientCtrl,
        nomerClientCtrl: _nomerClientCtrl,
        namaCustomerCtrl: _namaCustomerCtrl,
        telpCustomerCtrl: _telpCustomerCtrl,
        noInvoiceCtrl: _noInvoiceCtrl,
        showNamaCustomer: _task.namaCustomer.isEmpty,
        showTelpCustomer: _task.telpCustomer.isEmpty || _task.telpCustomer == '0',
        picker: _picker,
        onPhotosCapture: (list) => setState(() => _capturedPhotos = list),
        onSubmit: (catatan, namaClient, nomerClient, namaCustomer, telpCustomer, tipeProspek, noInvoice) => Navigator.pop(
          context,
          jsonEncode({
            'catatan': catatan,
            'nama_client': namaClient,
            'nomer_client': nomerClient,
            'nama_customer': namaCustomer,
            'telp_customer': telpCustomer,
            'tipe_prospek': tipeProspek,
            'no_invoice': noInvoice,
          }),
        ),
      ),
    );
  }

  Future<void> _showRescheduleDialog() async {
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: DateTime.now().add(const Duration(days: 1)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 30)),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.primary,
              onPrimary: Colors.white,
              onSurface: AppColors.textPrimary,
            ),
          ),
          child: child!,
        );
      },
    );
    if (pickedDate == null) return;

    if (!mounted) return;
    final TimeOfDay? pickedTime = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.primary,
              onPrimary: Colors.white,
              onSurface: AppColors.textPrimary,
            ),
          ),
          child: child!,
        );
      },
    );
    if (pickedTime == null) return;

    final newJadwal = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );

    if (!mounted) return;
    final reasonCtrl = TextEditingController();
    
    final reasonResult = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardAlt,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 20),
            Text('Alasan Penjadwalan Ulang', style: S.h2()),
            const SizedBox(height: 4),
            Text('Jadwal Baru: ${DateFormat('EEEE, dd MMMM yyyy • HH:mm', 'id').format(newJadwal)}',
                style: S.caption(AppColors.primaryLight)),
            const SizedBox(height: 20),
            Text('Tulis Alasan *', style: S.micro(AppColors.textSecondary)),
            const SizedBox(height: 6),
            TextField(
              controller: reasonCtrl,
              maxLines: 3,
              style: S.body(AppColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Misal: Toko tutup / Owner minta ganti hari...',
              ),
            ),
            const SizedBox(height: 20),
            GestureDetector(
              onTap: () {
                final reason = reasonCtrl.text.trim();
                if (reason.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Alasan wajib diisi')),
                  );
                  return;
                }
                Navigator.pop(context, reason);
              },
              child: Container(
                width: double.infinity,
                height: 52,
                decoration: AppTheme.btnDeco(radius: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.check_rounded, color: Colors.white, size: 20),
                    const SizedBox(width: 8),
                    Text('Konfirmasi Reschedule', style: S.btn()),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (reasonResult == null || reasonResult.isEmpty) return;

    if (!mounted) return;
    QuickAlert.show(
      context: context,
      type: QuickAlertType.loading,
      title: 'Menjadwalkan Ulang',
      text: 'Sedang memperbarui kunjungan...',
      barrierDismissible: false,
    );

    try {
      final msg = await context.read<SalesProvider>().doReschedule(
        kegiatanId: _task.kegiatanId,
        newJadwal: DateFormat('yyyy-MM-dd HH:mm:ss').format(newJadwal),
        reason: reasonResult,
      );
      if (!mounted) return;
      Navigator.pop(context); // Close loading

      QuickAlert.show(
        context: context,
        type: QuickAlertType.success,
        title: 'Berhasil Dijadwalkan Ulang',
        text: msg,
        confirmBtnColor: AppColors.success,
        onConfirmBtnTap: () {
          Navigator.pop(context); // Close alert
          Navigator.pop(context); // Close page
        },
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context); // Close loading
      QuickAlert.show(
        context: context,
        type: QuickAlertType.error,
        title: 'Gagal Reschedule',
        text: e.toString().replaceAll('Exception: ', ''),
        confirmBtnColor: AppColors.error,
      );
    }
  }

  void _showError(String msg) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(
        content: Text(msg, style: S.body(AppColors.textPrimary)),
        backgroundColor: AppColors.error,
      ));

  String _fmtTime(String? dt) {
    if (dt == null || dt.isEmpty) return '--:--';
    try { return DateFormat('HH:mm').format(DateTime.parse(dt)); }
    catch (_) { return dt; }
  }

  String _fmtDate(String dt) {
    try {
      return DateFormat('EEEE, dd MMMM yyyy • HH:mm', 'id')
          .format(DateTime.parse(dt));
    } catch (_) { return dt; }
  }

  void _openMaps() {
    final q = _customerLatLng != null
        ? '${_customerLatLng!.latitude},${_customerLatLng!.longitude}'
        : Uri.encodeComponent('${_task.alamatCustomer}, ${_task.kotaCustomer}');
    launchUrl(Uri.parse('https://www.google.com/maps/search/?api=1&query=$q'),
        mode: LaunchMode.externalApplication);
  }

  void _openWhatsApp() {
    String wa = _task.telpCustomer.replaceAll(RegExp(r'\D'), '');
    if (wa.startsWith('0')) wa = '62${wa.substring(1)}';
    launchUrl(Uri.parse('https://wa.me/$wa'),
        mode: LaunchMode.externalApplication);
  }

  void _viewFullImage(String imgUrl) {
    showDialog(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(10),
        child: Stack(
          alignment: Alignment.center,
          children: [
            InteractiveViewer(
              child: Image.network(
                imgUrl,
                fit: BoxFit.contain,
                loadingBuilder: (_, child, loadingProgress) {
                  if (loadingProgress == null) return child;
                  return const Center(child: CircularProgressIndicator(color: AppColors.primary));
                },
                errorBuilder: (_, __, ___) => const Center(
                  child: Text('Gagal memuat gambar', style: TextStyle(color: Colors.white)),
                ),
              ),
            ),
            Positioned(
              top: 10,
              right: 10,
              child: IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white, size: 30),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showEditReportSheet() async {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cardAlt,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _EditReportSheet(
        initialCatatan: _task.catatanVisit ?? '',
        initialPhotos: _task.clockOutPhotos,
        picker: _picker,
        onSubmit: (catatan, photos) async {
          Navigator.pop(context); // Close bottom sheet
          
          // Show loading overlay
          QuickAlert.show(
            context: context,
            type: QuickAlertType.loading,
            title: 'Memperbarui Laporan',
            text: 'Sedang menyimpan perubahan laporan kunjungan...',
            barrierDismissible: false,
          );

          try {
            List<String> finalImages = [];
            for (var item in photos) {
              if (item.isExisting) {
                finalImages.add(item.serverFilename!);
              } else {
                final bytes = await item.newFile!.readAsBytes();
                finalImages.add(base64Encode(bytes));
              }
            }

            final msg = await context.read<SalesProvider>().doUpdateReport(
              kegiatanId: _task.kegiatanId,
              catatan: catatan,
              images: finalImages,
            );

            if (!mounted) return;
            Navigator.pop(context); // Close loading overlay

            // Refresh local task state from provider
            final updatedTask = context.read<SalesProvider>().tasks.firstWhere(
              (element) => element.kegiatanId == _task.kegiatanId,
              orElse: () => _task,
            );

            setState(() {
              _task = updatedTask;
            });

            QuickAlert.show(
              context: context,
              type: QuickAlertType.success,
              title: 'Laporan Diperbarui!',
              text: msg,
              confirmBtnColor: AppColors.success,
            );
          } catch (e) {
            if (!mounted) return;
            Navigator.pop(context); // Close loading overlay
            QuickAlert.show(
              context: context,
              type: QuickAlertType.error,
              title: 'Gagal Memperbarui Laporan',
              text: e.toString().replaceAll('Exception: ', ''),
              confirmBtnColor: AppColors.error,
            );
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _task;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: CustomScrollView(
        slivers: [
          // ── Sliver App Bar ───────────────────────────
          SliverAppBar(
            backgroundColor: AppColors.surface,
            pinned: true,
            elevation: 0,
            leading: IconButton(
              onPressed: () => Navigator.pop(context),
              icon: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: const Icon(Icons.arrow_back_ios_new_rounded,
                    color: AppColors.textPrimary, size: 16),
              ),
            ),
            title: Text('Detail Kunjungan', style: S.h3()),
            centerTitle: true,
          ),

          // ── Content ──────────────────────────────────
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([

                // ── Customer Card ───────────────────────
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: AppTheme.cardDeco(accentColor: AppColors.primary),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Container(
                          width: 52, height: 52,
                          decoration: BoxDecoration(
                            gradient: AppColors.gradientPrimary,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(Icons.storefront_rounded,
                              color: Colors.white, size: 26),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(t.namaCustomer,
                                  style: S.h2(), maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                              if (t.kode != null)
                                Text('Kode: ${t.kode}',
                                    style: S.caption()),
                            ],
                          ),
                        ),
                      ]),
                      const SizedBox(height: 16),
                      Container(height: 1, color: AppColors.divider),
                      const SizedBox(height: 14),

                      // Info rows
                      _InfoRow(
                        icon: Icons.location_on_outlined,
                        text: '${t.alamatCustomer}, ${t.kotaCustomer}',
                        action: IconButton(
                          onPressed: _openMaps,
                          icon: const Icon(Icons.map_outlined,
                              size: 20, color: AppColors.info),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _InfoRow(
                        icon: Icons.calendar_today_outlined,
                        text: _fmtDate(t.jadwal),
                      ),
                      if (t.telpCustomer.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        _InfoRow(
                          icon: Icons.phone_outlined,
                          text: t.telpCustomer,
                          action: IconButton(
                            onPressed: _openWhatsApp,
                            icon: const Icon(Icons.chat_rounded,
                                size: 20, color: AppColors.success),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ),
                      ],
                      if (t.keterangan.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        _InfoRow(
                          icon: Icons.notes_rounded,
                          text: t.keterangan,
                        ),
                      ],
                      const SizedBox(height: 14),
                      Container(height: 1, color: AppColors.divider),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () {
                                final prov = context.read<SalesProvider>();
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => CreatePenitipanPage(
                                      salesId: prov.profile?.id ?? 0,
                                      namaSales: prov.profile?.nama ?? '',
                                      preselectedCustomerId: t.customerId,
                                      preselectedCustomerName: t.namaCustomer,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.inventory_2_outlined, size: 16),
                              label: const Text('Titip Barang di Toko Ini', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF0F172A),
                                side: const BorderSide(color: Color(0xFFCBD5E1)),
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ).animate().fadeIn(duration: 400.ms).slideY(begin: 0.1, end: 0),

                // ── Dokumentasi Toko / Lokasi Customer ──────────────────
                (() {
                  List<String> customerPhotos = [];
                  if (t.fotoCustomer != null && t.fotoCustomer!.isNotEmpty) {
                    try {
                      final decoded = jsonDecode(t.fotoCustomer!);
                      if (decoded is List) {
                        customerPhotos = decoded.map((e) => e.toString()).toList();
                      }
                    } catch (_) {}
                  }

                  if (customerPhotos.isEmpty) return const SizedBox.shrink();

                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration: AppTheme.cardDeco(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.photo_library_rounded,
                                  size: 16, color: AppColors.primary),
                              const SizedBox(width: 8),
                              Text('Dokumentasi Toko / Lokasi', style: S.h3()),
                            ],
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            height: 120,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: customerPhotos.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 12),
                              itemBuilder: (context, index) {
                                final photo = customerPhotos[index];
                                final imgUrl = 'https://jadwal.id-giti.com/staff/uploads/customer/$photo';
                                return GestureDetector(
                                  onTap: () {
                                    showDialog(
                                      context: context,
                                      builder: (_) => Dialog(
                                        backgroundColor: Colors.transparent,
                                        insetPadding: const EdgeInsets.all(10),
                                        child: Stack(
                                          alignment: Alignment.center,
                                          children: [
                                            InteractiveViewer(
                                              child: Image.network(
                                                imgUrl,
                                                fit: BoxFit.contain,
                                                loadingBuilder: (_, child, loadingProgress) {
                                                  if (loadingProgress == null) return child;
                                                  return const Center(child: CircularProgressIndicator(color: AppColors.primary));
                                                },
                                                errorBuilder: (_, __, ___) => const Center(
                                                  child: Text('Gagal memuat gambar', style: TextStyle(color: Colors.white)),
                                                ),
                                              ),
                                            ),
                                            Positioned(
                                              top: 10,
                                              right: 10,
                                              child: IconButton(
                                                icon: const Icon(Icons.close_rounded, color: Colors.white, size: 30),
                                                onPressed: () => Navigator.pop(context),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      width: 160,
                                      height: 120,
                                      decoration: BoxDecoration(
                                        border: Border.all(color: AppColors.border),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Image.network(
                                        imgUrl,
                                        fit: BoxFit.cover,
                                        loadingBuilder: (_, child, loadingProgress) {
                                          if (loadingProgress == null) return child;
                                          return const Center(child: CircularProgressIndicator(color: AppColors.primary));
                                        },
                                        errorBuilder: (_, __, ___) => const Center(
                                          child: Icon(Icons.image_not_supported_rounded, color: AppColors.textMuted),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ).animate().fadeIn(duration: 400.ms).slideY(begin: 0.1, end: 0);
                })(),

                const SizedBox(height: 16),

                // ── Status Timeline ─────────────────────
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: AppTheme.cardDeco(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.access_time_filled_rounded,
                              size: 16, color: AppColors.primary),
                          const SizedBox(width: 8),
                          Text('Status Kunjungan', style: S.h3()),
                        ],
                      ),
                      const SizedBox(height: 18),

                      // Timeline
                      Row(
                        children: [
                          _ClockNode(
                            label: 'Clock In',
                            time: t.sudahClockIn ? _fmtTime(t.ciAt) : '--:--',
                            icon: Icons.login_rounded,
                            active: t.sudahClockIn,
                            color: AppColors.primary,
                          ),
                          // Connector line
                          Expanded(
                            child: Container(
                              height: 3,
                              margin: const EdgeInsets.only(bottom: 22),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: t.sudahClockOut
                                      ? [AppColors.primary, AppColors.success]
                                      : [
                                          AppColors.primary.withOpacity(0.3),
                                          AppColors.border,
                                        ],
                                ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          _ClockNode(
                            label: 'Clock Out',
                            time: t.sudahClockOut ? _fmtTime(t.coAt) : '--:--',
                            icon: Icons.logout_rounded,
                            active: t.sudahClockOut,
                            color: AppColors.success,
                          ),
                        ],
                      ),

                      // Catatan visit
                      if (t.catatanVisit != null && t.catatanVisit!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.notes_rounded,
                                  size: 15, color: AppColors.textMuted),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(t.catatanVisit!,
                                    style: S.bodySm()),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ).animate(delay: 150.ms).fadeIn(duration: 400.ms).slideY(begin: 0.1, end: 0),

                // ── Foto Dokumentasi Laporan ─────────────────
                if (t.selesai && t.clockOutPhotos.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: AppTheme.cardDeco(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.photo_camera_rounded,
                                size: 16, color: AppColors.primary),
                            const SizedBox(width: 8),
                            Text('Dokumentasi Laporan', style: S.h3()),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${t.clockOutPhotos.length} foto',
                                style: S.micro(AppColors.primaryDark),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 130,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: t.clockOutPhotos.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 12),
                            itemBuilder: (context, index) {
                              final photo = t.clockOutPhotos[index];
                              final imgUrl = '${Api.Url}/storage/image/$photo';
                              final isVideo = photo.endsWith('.mp4') || photo.endsWith('.mov');
                              return GestureDetector(
                                onTap: () => _viewFullImage(imgUrl),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: Container(
                                    width: 170,
                                    height: 130,
                                    decoration: BoxDecoration(
                                      color: AppColors.bg,
                                      border: Border.all(color: AppColors.border),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: isVideo
                                        ? Center(
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                Icon(Icons.play_circle_fill_rounded,
                                                    color: AppColors.primary, size: 40),
                                                const SizedBox(height: 4),
                                                Text('Video', style: S.caption()),
                                              ],
                                            ),
                                          )
                                        : Image.network(
                                            imgUrl,
                                            fit: BoxFit.cover,
                                            loadingBuilder: (_, child, loadingProgress) {
                                              if (loadingProgress == null) return child;
                                              return Center(
                                                child: CircularProgressIndicator(
                                                  color: AppColors.primary,
                                                  strokeWidth: 2,
                                                  value: loadingProgress.expectedTotalBytes != null
                                                      ? loadingProgress.cumulativeBytesLoaded /
                                                          loadingProgress.expectedTotalBytes!
                                                      : null,
                                                ),
                                              );
                                            },
                                            errorBuilder: (_, __, ___) => const Center(
                                              child: Column(
                                                mainAxisAlignment: MainAxisAlignment.center,
                                                children: [
                                                  Icon(Icons.image_not_supported_rounded,
                                                      color: AppColors.textMuted, size: 28),
                                                  SizedBox(height: 4),
                                                  Text('Gagal memuat',
                                                      style: TextStyle(
                                                          fontSize: 10,
                                                          color: AppColors.textMuted)),
                                                ],
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ).animate(delay: 170.ms).fadeIn(duration: 400.ms).slideY(begin: 0.1, end: 0),
                ],

                // ── Map Card ────────────────────────────
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: AppTheme.cardDeco(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.map_rounded,
                                  size: 16, color: AppColors.primary),
                              const SizedBox(width: 8),
                              Text('Peta Lokasi', style: S.h3()),
                            ],
                          ),
                          Row(
                            children: [
                              if (_customerLatLng != null)
                                IconButton(
                                  icon: const Icon(Icons.flag, color: Colors.red, size: 18),
                                  onPressed: () => _mapController.move(_customerLatLng!, 15.0),
                                  tooltip: 'Lokasi Toko',
                                ),
                              if (_userLatLng != null)
                                IconButton(
                                  icon: const Icon(Icons.my_location, color: Colors.blue, size: 18),
                                  onPressed: () => _mapController.move(_userLatLng!, 15.0),
                                  tooltip: 'Lokasi Saya',
                                ),
                              IconButton(
                                icon: const Icon(Icons.directions_rounded, color: Colors.green, size: 20),
                                onPressed: _openMaps,
                                tooltip: 'Petunjuk Arah (Google Maps)',
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          height: 200,
                          color: AppColors.bg,
                          child: Stack(
                            children: [
                              FlutterMap(
                                mapController: _mapController,
                                options: MapOptions(
                                  initialCenter: _customerLatLng ?? _userLatLng ?? const LatLng(-6.200000, 106.816666),
                                  initialZoom: 15.0,
                                ),
                                children: [
                                  TileLayer(
                                    urlTemplate: 'https://{s}.google.com/vt/lyrs=m&hl=id&x={x}&y={y}&z={z}',
                                    subdomains: const ['mt0', 'mt1', 'mt2', 'mt3'],
                                    userAgentPackageName: 'com.loewix.sales',
                                  ),
                                  if (_customerLatLng != null)
                                    CircleLayer(
                                      circles: [
                                        CircleMarker(
                                          point: _customerLatLng!,
                                          radius: t.radGeofence.toDouble(),
                                          useRadiusInMeter: true,
                                          color: AppColors.primary.withOpacity(0.14),
                                          borderColor: AppColors.primary,
                                          borderStrokeWidth: 1.8,
                                        ),
                                      ],
                                    ),
                                  if (_customerLatLng != null && _userLatLng != null)
                                    PolylineLayer(
                                      polylines: [
                                        Polyline(
                                          points: [_userLatLng!, _customerLatLng!],
                                          strokeWidth: 3.5,
                                          color: AppColors.primary,
                                          isDotted: true,
                                        ),
                                      ],
                                    ),
                                  MarkerLayer(
                                    markers: [
                                      if (_customerLatLng != null)
                                        Marker(
                                          point: _customerLatLng!,
                                          width: 38,
                                          height: 38,
                                          child: Container(
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(11),
                                              gradient: const LinearGradient(
                                                colors: [Color(0xFFEF4444), Color(0xFFB91C1C)],
                                              ),
                                              border: Border.all(color: Colors.white, width: 2),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black.withOpacity(0.28),
                                                  blurRadius: 6,
                                                  offset: const Offset(0, 3),
                                                ),
                                              ],
                                            ),
                                            child: const Icon(Icons.storefront_rounded,
                                                color: Colors.white, size: 18),
                                          ),
                                        ),
                                      if (_userLatLng != null)
                                        Marker(
                                          point: _userLatLng!,
                                          width: 48,
                                          height: 48,
                                          child: Image.asset(
                                            'assets/images/sales_motor_3d.png',
                                            width: 46,
                                            height: 46,
                                            fit: BoxFit.contain,
                                            filterQuality: FilterQuality.high,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                              if (_isGeocoding)
                                Container(
                                  color: Colors.white.withOpacity(0.7),
                                  child: const Center(
                                    child: CircularProgressIndicator(color: AppColors.primary),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ).animate(delay: 180.ms).fadeIn(duration: 400.ms).slideY(begin: 0.1, end: 0),

                const SizedBox(height: 28),

                // ── Action Buttons ──────────────────────
                if (_gpsLoading)
                  Center(
                    child: Column(
                      children: [
                        const CircularProgressIndicator(color: AppColors.primary),
                        const SizedBox(height: 10),
                        Text('Mendapatkan lokasi GPS...',
                            style: S.caption()),
                      ],
                    ),
                  ).animate().fadeIn(duration: 300.ms)
                else if (!t.sudahClockIn)
                  SlideAction(
                    key: _slideKeyCI,
                    text: 'Geser untuk Clock In',
                    textStyle: S.body(AppColors.textSecondary),
                    innerColor: AppColors.primary,
                    outerColor: AppColors.primaryDark.withOpacity(0.35),
                    sliderButtonIcon: const Icon(Icons.login_rounded,
                        color: Colors.white, size: 26),
                    elevation: 0,
                    borderRadius: 18,
                    height: 62,
                    onSubmit: () { _doClockIn(); return null; },
                  ).animate(delay: 200.ms).fadeIn(duration: 500.ms).slideY(begin: 0.2, end: 0)
                else if (t.sedangBerjalan) ...[
                  if (_buildSalesOfficeCheckoutLockInfo(useFinishedTime: false) != null) ...[
                    _PulsingSalesOfficeWarningBanner(
                      info: _buildSalesOfficeCheckoutLockInfo(useFinishedTime: false)!,
                    ),
                    const SizedBox(height: 14),
                  ],
                  SlideAction(
                    key: _slideKeyCO,
                    text: 'Geser untuk Clock Out',
                    textStyle: S.body(AppColors.textSecondary),
                    innerColor: AppColors.success,
                    outerColor: AppColors.successBg,
                    sliderButtonIcon: const Icon(Icons.logout_rounded,
                        color: Colors.white, size: 26),
                    elevation: 0,
                    borderRadius: 18,
                    height: 62,
                    onSubmit: () { _doClockOut(); return null; },
                  ).animate(delay: 200.ms).fadeIn(duration: 500.ms).slideY(begin: 0.2, end: 0),
                ],
                if (!t.selesai) ...[
                  const SizedBox(height: 12),
                  GestureDetector(
                    onTap: _showRescheduleDialog,
                    child: Container(
                      width: double.infinity,
                      height: 52,
                      decoration: BoxDecoration(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: AppColors.border, width: 1.5),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.event_repeat_rounded, color: AppColors.textSecondary, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            'Jadwalkan Ulang Kunjungan',
                            style: S.body(AppColors.textSecondary).copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ).animate(delay: 250.ms).fadeIn(duration: 500.ms).slideY(begin: 0.2, end: 0),
                ] else ...[
                  Column(
                    children: [
                      if (_buildSalesOfficeCheckoutLockInfo(useFinishedTime: true) != null) ...[
                        _PulsingSalesOfficeWarningBanner(
                          info: _buildSalesOfficeCheckoutLockInfo(useFinishedTime: true)!,
                        ),
                        const SizedBox(height: 12),
                      ],
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: AppColors.success.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                              color: AppColors.success.withOpacity(0.3)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.check_circle_rounded,
                                color: AppColors.success, size: 24),
                            const SizedBox(width: 10),
                            Text('Kunjungan Selesai',
                                style: S.h3(AppColors.success)),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      // ── Edit Laporan Kunjungan Button ──────
                      GestureDetector(
                        onTap: _showEditReportSheet,
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 18),
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: AppColors.primary.withOpacity(0.4)),
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.primary.withOpacity(0.08),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.edit_note_rounded,
                                  color: AppColors.primaryDark, size: 22),
                              const SizedBox(width: 8),
                              Text('Edit Laporan Kunjungan',
                                  style: S.body(AppColors.primaryDark)),
                              const SizedBox(width: 4),
                              Icon(Icons.arrow_forward_ios_rounded,
                                  color: AppColors.primaryDark, size: 14),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ).animate(delay: 200.ms).fadeIn(duration: 500.ms),
                ],

                const SizedBox(height: 16),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  bool _isCurrentSalesTesting() {
    final prof = context.read<SalesProvider>().profile;
    if (prof == null) return false;
    final nik = prof.nik.trim();
    return nik == '999001' ||
        nik == '999002' ||
        nik == '999003' ||
        prof.nama.toLowerCase().contains('testing');
  }

  bool _hasOtherRemainingVisitToday() {
    final allTasks = context.read<SalesProvider>().tasks;
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    for (final item in allTasks) {
      if (item.kegiatanId == _task.kegiatanId) continue;
      if (!item.jadwal.startsWith(todayStr)) continue;
      if (!item.sudahClockOut &&
          item.statusKegiatan.toLowerCase() != 'selesai' &&
          item.statusKegiatan.toLowerCase() != 'dibatalkan') {
        return true;
      }
    }
    return false;
  }

  Map<String, String>? _buildSalesOfficeCheckoutLockInfo({required bool useFinishedTime}) {
    final now = DateTime.now();
    if (now.year < 2027 && !_isCurrentSalesTesting()) {
      return null;
    }
    if (!useFinishedTime && _hasOtherRemainingVisitToday()) {
      return null;
    }

    double? lat = double.tryParse(_task.latKegiatan ?? '') ??
        double.tryParse(_task.latCustomer ?? '') ??
        _customerLatLng?.latitude ??
        _userLatLng?.latitude;
    double? lon = double.tryParse(_task.lonKegiatan ?? '') ??
        double.tryParse(_task.lonCustomer ?? '') ??
        _customerLatLng?.longitude ??
        _userLatLng?.longitude;
    if (lat == null || lon == null || (lat == 0 && lon == 0)) {
      return null;
    }

    DateTime checkDt = now;
    if (useFinishedTime) {
      final coStr = _task.coAt ?? '';
      final parsed = DateTime.tryParse(coStr);
      if (parsed == null) return null;
      if (parsed.year != now.year || parsed.month != now.month || parsed.day != now.day) {
        return null;
      }
      if (_hasOtherRemainingVisitToday()) return null;
      checkDt = parsed;
    }

    const officeLat = -6.130189784035325;
    const officeLon = 106.75142085117402;
    final distMeters = Geolocator.distanceBetween(lat, lon, officeLat, officeLon);
    final distRounded = ((distMeters / 1000.0) * 10).round() / 10.0;

    final bool isSaturday = checkDt.weekday == DateTime.saturday;
    final int baseEndMin = isSaturday ? 13 * 60 : (17 * 60 + 30);
    int buffer = 0;
    String tier;
    if (distRounded > 40.0) {
      buffer = 120;
      tier = 'Luar Kota >40km';
    } else if (distRounded >= 25.0) {
      buffer = 90;
      tier = 'Jauh 25-40km';
    } else if (distRounded >= 15.0) {
      buffer = 60;
      tier = 'Menengah 15-25km';
    } else {
      buffer = 0;
      tier = 'Dekat <15km';
    }
    int minOutMin = baseEndMin - buffer;
    if (minOutMin < 11 * 60 + 15) {
      minOutMin = 11 * 60 + 15;
    }
    final currMin = checkDt.hour * 60 + checkDt.minute;
    if (currMin >= minOutMin) {
      return null;
    }

    final hh = (minOutMin ~/ 60).toString().padLeft(2, '0');
    final mm = (minOutMin % 60).toString().padLeft(2, '0');
    final minTimeStr = '$hh:$mm WIB';
    final subtitle = distRounded < 15.0
        ? 'Jarak ${distRounded.toStringAsFixed(1)} km (< 15 km dari kantor) & belum pukul $minTimeStr. Silakan kembali ke kantor untuk Absen Pulang.'
        : 'Jarak ${distRounded.toStringAsFixed(1)} km ($tier), selesai sebelum batas pulang lapangan ($minTimeStr). Silakan kembali ke kantor untuk Absen Pulang.';

    return {
      'title': 'ABSEN PULANG TERKUNCI — SILAKAN KE KANTOR',
      'subtitle': subtitle,
      'distance_label': '${distRounded.toStringAsFixed(1)} km',
      'tier': tier,
      'min_time': minTimeStr,
    };
  }

  Future<void> _showSalesOfficeWarningDialog({
    required String title,
    required String badgeText,
    required String message,
    required VoidCallback onConfirm,
  }) async {
    HapticFeedback.heavyImpact();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0xFF0F172A).withOpacity(0.78),
      builder: (dialogCtx) => _SalesReturnOfficeWarningDialog(
        title: title,
        badgeText: badgeText,
        message: message,
        onConfirm: () {
          Navigator.of(dialogCtx).pop();
          onConfirm();
        },
      ),
    );
  }
}

// ── Info Row ─────────────────────────────────────────────
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;
  const _InfoRow({required this.icon, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: S.bodySm()),
        ),
        if (action != null) action!,
      ],
    );
  }
}

// ── Clock Node ───────────────────────────────────────────
class _ClockNode extends StatelessWidget {
  final String label;
  final String time;
  final IconData icon;
  final bool active;
  final Color color;
  const _ClockNode({
    required this.label, required this.time, required this.icon,
    required this.active, required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 52, height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? color.withOpacity(0.15) : AppColors.bg,
            border: Border.all(
              color: active ? color : AppColors.border,
              width: active ? 2.5 : 1.5,
            ),
            boxShadow: active
                ? [BoxShadow(color: color.withOpacity(0.2),
                    blurRadius: 12, spreadRadius: 1)]
                : [],
          ),
          child: Icon(icon, color: active ? color : AppColors.textMuted, size: 24),
        ),
        const SizedBox(height: 6),
        Text(label, style: S.label()),
        Text(time,
            style: active ? S.h3(color) : S.h3(AppColors.textMuted)),
      ],
    );
  }
}

// ── Catatan + Foto Bottom Sheet ──────────────────────────
class _CatatanSheet extends StatefulWidget {
  final TextEditingController ctrl;
  final TextEditingController namaClientCtrl;
  final TextEditingController nomerClientCtrl;
  final TextEditingController namaCustomerCtrl;
  final TextEditingController telpCustomerCtrl;
  final TextEditingController noInvoiceCtrl;
  final bool showNamaCustomer;
  final bool showTelpCustomer;
  final ImagePicker picker;
  final ValueChanged<List<XFile>> onPhotosCapture;
  final void Function(String catatan, String namaClient, String nomerClient, String namaCustomer, String telpCustomer, String tipeProspek, String noInvoice) onSubmit;
  const _CatatanSheet({
    required this.ctrl,
    required this.namaClientCtrl,
    required this.nomerClientCtrl,
    required this.namaCustomerCtrl,
    required this.telpCustomerCtrl,
    required this.noInvoiceCtrl,
    required this.showNamaCustomer,
    required this.showTelpCustomer,
    required this.picker,
    required this.onPhotosCapture,
    required this.onSubmit,
  });

  @override
  State<_CatatanSheet> createState() => _CatatanSheetState();
}

class _CatatanSheetState extends State<_CatatanSheet> {
  final List<XFile> _photos = [];
  String _selectedProspek = 'Biasa';
  bool _adaPenjualan = false;

  Future<void> _pickPhoto(ImageSource source, {bool isVideo = false}) async {
    Navigator.pop(context); // close source picker
    if (_photos.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Maksimal 5 file dokumentasi.')),
      );
      return;
    }
    
    XFile? f;
    if (isVideo) {
      f = await widget.picker.pickVideo(source: source);
    } else {
      f = await widget.picker.pickImage(
          source: source, imageQuality: 75, maxWidth: 1280);
    }

    if (f != null && mounted) {
      setState(() {
        _photos.add(f!);
      });
      widget.onPhotosCapture(_photos);
    }
  }

  void _showSourcePicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.cardAlt,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(width: 40, height: 4,
                decoration: BoxDecoration(color: AppColors.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.camera_alt_rounded, color: AppColors.primary),
              ),
              title: Text('Ambil Foto (Kamera)', style: S.bodyLg()),
              subtitle: Text('Gunakan kamera untuk memotret', style: S.caption()),
              onTap: () => _pickPhoto(ImageSource.camera, isVideo: false),
            ),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.videocam_rounded, color: AppColors.primary),
              ),
              title: Text('Ambil Video (Kamera)', style: S.bodyLg()),
              subtitle: Text('Rekam video pendek', style: S.caption()),
              onTap: () => _pickPhoto(ImageSource.camera, isVideo: true),
            ),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.info.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.photo_library_rounded, color: AppColors.info),
              ),
              title: Text('Pilih dari Galeri (Foto/Video)', style: S.bodyLg()),
              subtitle: Text('Pilih dari album penyimpanan', style: S.caption()),
              onTap: () => _pickPhoto(ImageSource.gallery, isVideo: false),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildProspekBtn(String label, Color color) {
    final isSelected = _selectedProspek == label;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() {
            _selectedProspek = label;
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? color.withOpacity(0.12) : AppColors.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected ? color : AppColors.border,
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Text(
            label,
            style: S.body(isSelected ? color : AppColors.textSecondary).copyWith(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20, right: 20, top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40, height: 4,
                decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 20),

            Text('Selesaikan Kunjungan', style: S.h2()),
            const SizedBox(height: 4),
            Text('Isi catatan dan opsional foto/video dokumentasi',
                style: S.caption()),
            const SizedBox(height: 20),

            // Catatan field
            Text('Catatan Kunjungan *', style: S.micro(AppColors.textSecondary)),
            const SizedBox(height: 6),
            TextField(
              controller: widget.ctrl,
              maxLines: 3,
              style: S.body(AppColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Tuliskan hasil atau catatan kunjungan...',
              ),
            ),
            const SizedBox(height: 16),

            // Nama Client field
            Text('Nama Client *', style: S.micro(AppColors.textSecondary)),
            const SizedBox(height: 6),
            TextField(
              controller: widget.namaClientCtrl,
              style: S.body(AppColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Tuliskan nama client...',
              ),
            ),
            const SizedBox(height: 16),

            // Nomor Client field
            Text('Nomor Client *', style: S.micro(AppColors.textSecondary)),
            const SizedBox(height: 6),
            TextField(
              controller: widget.nomerClientCtrl,
              keyboardType: TextInputType.phone,
              style: S.body(AppColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Tuliskan nomor telepon client...',
              ),
            ),
            const SizedBox(height: 16),

            // Conditional Customer Name input
            if (widget.showNamaCustomer) ...[
              Text('Nama Customer *', style: S.micro(AppColors.textSecondary)),
              const SizedBox(height: 6),
              TextField(
                controller: widget.namaCustomerCtrl,
                style: S.body(AppColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Lengkapi Nama Customer (Toko)...',
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Conditional Customer Phone input
            if (widget.showTelpCustomer) ...[
              Text('Nomor Telepon Customer *', style: S.micro(AppColors.textSecondary)),
              const SizedBox(height: 6),
              TextField(
                controller: widget.telpCustomerCtrl,
                keyboardType: TextInputType.phone,
                style: S.body(AppColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Lengkapi Nomor Telepon Customer (Toko)...',
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Kategori Prospek
            Text('Kategori Prospek Customer *', style: S.micro(AppColors.textSecondary)),
            const SizedBox(height: 8),
            Row(
              children: [
                _buildProspekBtn('Biasa', Colors.grey),
                const SizedBox(width: 8),
                _buildProspekBtn('Peluang', AppColors.success),
                const SizedBox(width: 8),
                _buildProspekBtn('Menengah', AppColors.warning),
                const SizedBox(width: 8),
                _buildProspekBtn('Rumit', AppColors.error),
              ],
            ),
            const SizedBox(height: 16),

            // Ada Penjualan Toggle
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Ada Penjualan?', style: S.body(AppColors.textPrimary)),
                Switch(
                  value: _adaPenjualan,
                  onChanged: (val) {
                    setState(() {
                      _adaPenjualan = val;
                    });
                  },
                  activeColor: AppColors.primary,
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_adaPenjualan) ...[
              Text('Nomor Invoice *', style: S.micro(AppColors.textSecondary)),
              const SizedBox(height: 6),
              TextField(
                controller: widget.noInvoiceCtrl,
                style: S.body(AppColors.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Tuliskan nomor invoice...',
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Photo section
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Dokumentasi (${_photos.length}/5)',
                    style: S.micro(AppColors.textSecondary)),
                if (_photos.length < 5)
                  GestureDetector(
                    onTap: _showSourcePicker,
                    child: Text('Tambah File',
                        style: S.caption(AppColors.primaryLight)),
                  ),
              ],
            ),
            const SizedBox(height: 8),

            if (_photos.isNotEmpty)
              SizedBox(
                height: 90,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _photos.length,
                  itemBuilder: (context, index) {
                    final file = _photos[index];
                    final isVideo = file.path.endsWith('.mp4') ||
                        file.path.endsWith('.mov') ||
                        file.path.endsWith('.3gp');

                    return Container(
                      margin: const EdgeInsets.only(right: 10),
                      width: 90,
                      child: Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              color: AppColors.bg,
                              width: 90,
                              height: 90,
                              child: isVideo
                                  ? const Center(
                                      child: Icon(
                                        Icons.play_circle_fill_rounded,
                                        color: AppColors.primary,
                                        size: 32,
                                      ),
                                    )
                                  : Image.file(
                                      File(file.path),
                                      fit: BoxFit.cover,
                                    ),
                            ),
                          ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: GestureDetector(
                              onTap: () {
                                setState(() {
                                  _photos.removeAt(index);
                                });
                                widget.onPhotosCapture(_photos);
                              },
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: const BoxDecoration(
                                  color: AppColors.error,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.close,
                                  color: Colors.white,
                                  size: 14,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              )
            else
              GestureDetector(
                onTap: _showSourcePicker,
                child: Container(
                  height: 80,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: AppColors.bg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: AppColors.border, style: BorderStyle.solid),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.add_a_photo_outlined,
                          color: AppColors.textMuted, size: 24),
                      const SizedBox(height: 6),
                      Text('Tambah Foto / Video', style: S.caption()),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: 20),

            // Submit
            GestureDetector(
              onTap: () {
                final catatan = widget.ctrl.text.trim();
                final namaClient = widget.namaClientCtrl.text.trim();
                final nomerClient = widget.nomerClientCtrl.text.trim();
                final namaCustomer = widget.namaCustomerCtrl.text.trim();
                final telpCustomer = widget.telpCustomerCtrl.text.trim();
                final noInvoice = _adaPenjualan ? widget.noInvoiceCtrl.text.trim() : '';

                if (catatan.isEmpty) {
                  _showError('Catatan wajib diisi');
                  return;
                }
                if (namaClient.isEmpty) {
                  _showError('Nama Client wajib diisi');
                  return;
                }
                if (nomerClient.isEmpty) {
                  _showError('Nomor Client wajib diisi');
                  return;
                }
                if (widget.showNamaCustomer && namaCustomer.isEmpty) {
                  _showError('Nama Customer wajib diisi');
                  return;
                }
                if (widget.showTelpCustomer && telpCustomer.isEmpty) {
                  _showError('Nomor Telepon Customer wajib diisi');
                  return;
                }
                if (_adaPenjualan && noInvoice.isEmpty) {
                  _showError('Nomor Invoice wajib diisi');
                  return;
                }

                widget.onSubmit(
                  catatan,
                  namaClient,
                  nomerClient,
                  namaCustomer,
                  telpCustomer,
                  _selectedProspek,
                  noInvoice,
                );
              },
              child: Container(
                width: double.infinity,
                height: 52,
                decoration: AppTheme.btnDeco(radius: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.check_rounded, color: Colors.white, size: 20),
                    const SizedBox(width: 8),
                    Text('Konfirmasi Clock Out', style: S.btn()),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: S.body(Colors.white)),
        backgroundColor: AppColors.error,
      ),
    );
  }
}

// ── Photo Item Model (for edit report) ───────────────────
class _PhotoItem {
  final String? serverFilename; // existing photo from server
  final XFile? newFile;         // newly picked file from device

  _PhotoItem.existing(this.serverFilename) : newFile = null;
  _PhotoItem.picked(this.newFile) : serverFilename = null;

  bool get isExisting => serverFilename != null;
}

// ── Edit Report Bottom Sheet ─────────────────────────────
class _EditReportSheet extends StatefulWidget {
  final String initialCatatan;
  final List<String> initialPhotos;
  final ImagePicker picker;
  final Future<void> Function(String catatan, List<_PhotoItem> photos) onSubmit;

  const _EditReportSheet({
    required this.initialCatatan,
    required this.initialPhotos,
    required this.picker,
    required this.onSubmit,
  });

  @override
  State<_EditReportSheet> createState() => _EditReportSheetState();
}

class _EditReportSheetState extends State<_EditReportSheet> {
  late TextEditingController _catCtrl;
  late List<_PhotoItem> _items;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _catCtrl = TextEditingController(text: widget.initialCatatan);
    _items = widget.initialPhotos
        .map((fn) => _PhotoItem.existing(fn))
        .toList();
  }

  @override
  void dispose() {
    _catCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile(ImageSource source, {bool isVideo = false}) async {
    Navigator.pop(context); // close source picker
    if (_items.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Maksimal 5 file dokumentasi.')),
      );
      return;
    }
    XFile? f;
    if (isVideo) {
      f = await widget.picker.pickVideo(source: source);
    } else {
      f = await widget.picker.pickImage(
          source: source, imageQuality: 75, maxWidth: 1280);
    }
    if (f != null && mounted) {
      setState(() => _items.add(_PhotoItem.picked(f)));
    }
  }

  void _showSourcePicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.cardAlt,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(width: 40, height: 4,
                decoration: BoxDecoration(color: AppColors.border,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.camera_alt_rounded, color: AppColors.primary),
              ),
              title: Text('Ambil Foto (Kamera)', style: S.bodyLg()),
              subtitle: Text('Gunakan kamera untuk memotret', style: S.caption()),
              onTap: () => _pickFile(ImageSource.camera, isVideo: false),
            ),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.videocam_rounded, color: AppColors.primary),
              ),
              title: Text('Ambil Video (Kamera)', style: S.bodyLg()),
              subtitle: Text('Rekam video pendek', style: S.caption()),
              onTap: () => _pickFile(ImageSource.camera, isVideo: true),
            ),
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.info.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.photo_library_rounded, color: AppColors.info),
              ),
              title: Text('Pilih dari Galeri (Foto/Video)', style: S.bodyLg()),
              subtitle: Text('Pilih dari album penyimpanan', style: S.caption()),
              onTap: () => _pickFile(ImageSource.gallery, isVideo: false),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildPhotoThumbnail(int index) {
    final item = _items[index];
    Widget thumbnail;

    if (item.isExisting) {
      final url = '${Api.Url}/storage/image/${item.serverFilename}';
      final isVideo = item.serverFilename!.endsWith('.mp4') ||
          item.serverFilename!.endsWith('.mov');
      thumbnail = isVideo
          ? const Center(
              child: Icon(Icons.play_circle_fill_rounded,
                  color: AppColors.primary, size: 32))
          : Image.network(url, fit: BoxFit.cover,
              loadingBuilder: (_, child, lp) {
                if (lp == null) return child;
                return const Center(
                    child: CircularProgressIndicator(
                        color: AppColors.primary, strokeWidth: 2));
              },
              errorBuilder: (_, __, ___) => const Center(
                  child: Icon(Icons.image_not_supported_rounded,
                      color: AppColors.textMuted)));
    } else {
      final path = item.newFile!.path;
      final isVideo = path.endsWith('.mp4') ||
          path.endsWith('.mov') ||
          path.endsWith('.3gp');
      thumbnail = isVideo
          ? const Center(
              child: Icon(Icons.play_circle_fill_rounded,
                  color: AppColors.primary, size: 32))
          : Image.file(File(path), fit: BoxFit.cover);
    }

    return Container(
      margin: const EdgeInsets.only(right: 10),
      width: 90,
      height: 90,
      child: Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(width: 90, height: 90, child: thumbnail),
          ),
          Positioned(
            top: 4,
            right: 4,
            child: GestureDetector(
              onTap: () => setState(() => _items.removeAt(index)),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: const BoxDecoration(
                  color: AppColors.error,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.close, color: Colors.white, size: 13),
              ),
            ),
          ),
          // Badge: existing vs new
          if (item.isExisting)
            Positioned(
              bottom: 4,
              left: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text('Server',
                    style: TextStyle(color: Colors.white, fontSize: 8)),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20, right: 20, top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Handle
          Center(
            child: Container(
              width: 40, height: 4,
              decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(height: 20),

          Row(
            children: [
              const Icon(Icons.edit_note_rounded,
                  color: AppColors.primary, size: 22),
              const SizedBox(width: 8),
              Text('Edit Laporan Kunjungan', style: S.h2()),
            ],
          ),
          const SizedBox(height: 4),
          Text('Ubah catatan dan kelola dokumentasi foto/video',
              style: S.caption()),
          const SizedBox(height: 20),

          // Catatan field
          Text('Catatan Kunjungan', style: S.micro(AppColors.textSecondary)),
          const SizedBox(height: 6),
          TextField(
            controller: _catCtrl,
            maxLines: 3,
            style: S.body(AppColors.textPrimary),
            decoration: const InputDecoration(
              hintText: 'Tuliskan catatan kunjungan...',
            ),
          ),
          const SizedBox(height: 16),

          // Photos section
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Dokumentasi (${_items.length}/5)',
                  style: S.micro(AppColors.textSecondary)),
              if (_items.length < 5)
                GestureDetector(
                  onTap: _showSourcePicker,
                  child: Row(
                    children: [
                      const Icon(Icons.add_photo_alternate_outlined,
                          color: AppColors.primaryLight, size: 16),
                      const SizedBox(width: 4),
                      Text('Tambah', style: S.caption(AppColors.primaryLight)),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (_items.isNotEmpty)
            SizedBox(
              height: 95,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _items.length,
                itemBuilder: (_, i) => _buildPhotoThumbnail(i),
              ),
            )
          else
            GestureDetector(
              onTap: _showSourcePicker,
              child: Container(
                height: 80,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: AppColors.border, style: BorderStyle.solid),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.add_a_photo_outlined,
                        color: AppColors.textMuted, size: 24),
                    const SizedBox(height: 6),
                    Text('Tambah Foto / Video', style: S.caption()),
                  ],
                ),
              ),
            ),

          const SizedBox(height: 20),

          // Submit button
          GestureDetector(
            onTap: _submitting
                ? null
                : () {
                    final catatan = _catCtrl.text.trim();
                    setState(() => _submitting = true);
                    widget.onSubmit(catatan, List.from(_items));
                  },
            child: Container(
              width: double.infinity,
              height: 52,
              decoration: AppTheme.btnDeco(radius: 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: _submitting
                    ? [
                        const SizedBox(
                          width: 20, height: 20,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2),
                        ),
                        const SizedBox(width: 10),
                        Text('Menyimpan...', style: S.btn()),
                      ]
                    : [
                        const Icon(Icons.save_rounded,
                            color: Colors.white, size: 20),
                        const SizedBox(width: 8),
                        Text('Simpan Perubahan', style: S.btn()),
                      ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PulsingSalesOfficeWarningBanner extends StatefulWidget {
  final Map<String, String> info;
  const _PulsingSalesOfficeWarningBanner({required this.info});

  @override
  State<_PulsingSalesOfficeWarningBanner> createState() =>
      _PulsingSalesOfficeWarningBannerState();
}

class _PulsingSalesOfficeWarningBannerState
    extends State<_PulsingSalesOfficeWarningBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = _ctrl.value;
        return Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color.lerp(const Color(0xFFFFFBEB), const Color(0xFFFEF2F2), t)!,
                Color.lerp(const Color(0xFFFEF3C7), const Color(0xFFFEE2E2), t)!,
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: Color.lerp(const Color(0xFFF59E0B), const Color(0xFFDC2626), t)!,
              width: 1.6,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFEF4444).withOpacity(0.12 + 0.18 * t),
                blurRadius: 8 + 8 * t,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Transform.scale(
                scale: 0.94 + 0.12 * t,
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFF59E0B), Color(0xFFDC2626)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Center(
                    child: Icon(Icons.lock_clock_rounded, color: Colors.white, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.info['title'] ?? 'ABSEN PULANG TERKUNCI — SILAKAN KE KANTOR',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFB91C1C),
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      widget.info['subtitle'] ?? 'Silakan kembali ke kantor untuk melakukan Absen Pulang.',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF7C2D12),
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SalesReturnOfficeWarningDialog extends StatefulWidget {
  final String title;
  final String badgeText;
  final String message;
  final VoidCallback onConfirm;

  const _SalesReturnOfficeWarningDialog({
    required this.title,
    required this.badgeText,
    required this.message,
    required this.onConfirm,
  });

  @override
  State<_SalesReturnOfficeWarningDialog> createState() =>
      _SalesReturnOfficeWarningDialogState();
}

class _SalesReturnOfficeWarningDialogState
    extends State<_SalesReturnOfficeWarningDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        child: Container(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: const Color(0xFFFCA5A5), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFDC2626).withOpacity(0.28),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _pulseCtrl,
                builder: (context, _) {
                  final t = _pulseCtrl.value;
                  return SizedBox(
                    width: 96,
                    height: 96,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 76 + 20 * t,
                          height: 76 + 20 * t,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xFFEF4444).withOpacity(0.18 * (1 - 0.5 * t)),
                          ),
                        ),
                        Transform.scale(
                          scale: 0.95 + 0.10 * t,
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: const LinearGradient(
                                colors: [Color(0xFFF59E0B), Color(0xFFDC2626)],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFFDC2626).withOpacity(0.38),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.warning_amber_rounded,
                              color: Colors.white,
                              size: 40,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFFFECACA)),
                ),
                child: Text(
                  widget.badgeText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFB91C1C),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                widget.message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF475569),
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: widget.onConfirm,
                  icon: const Icon(Icons.apartment_rounded, size: 20),
                  label: const Text(
                    'Mengerti, Silakan ke Kantor',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFDC2626),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
