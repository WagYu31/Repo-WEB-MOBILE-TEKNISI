<?php
header('Content-Type: application/json; charset=utf-8');
header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Methods: GET, POST, OPTIONS');
header('Access-Control-Allow-Headers: Content-Type, Authorization, X-Requested-With');

if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') {
    http_response_code(200);
    exit();
}

include_once __DIR__ . '/conn.php';

// Auto-create live location table if it does not exist
$createTableQuery = "CREATE TABLE IF NOT EXISTS `teknisi_live_location` (
    `id` INT AUTO_INCREMENT PRIMARY KEY,
    `teknisi_id` INT NOT NULL UNIQUE,
    `latitude` VARCHAR(50) NOT NULL,
    `longitude` VARCHAR(50) NOT NULL,
    `accuracy` VARCHAR(50) DEFAULT NULL,
    `speed` VARCHAR(50) DEFAULT NULL,
    `heading` VARCHAR(50) DEFAULT NULL,
    `is_mock` TINYINT(1) DEFAULT 0,
    `gps_disabled` TINYINT(1) DEFAULT 0,
    `battery` VARCHAR(20) DEFAULT NULL,
    `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    INDEX (`teknisi_id`),
    INDEX (`updated_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;";
$conn->query($createTableQuery);

// Auto-add gps_disabled column on existing table if not yet present
$colCheck = $conn->query("SHOW COLUMNS FROM `teknisi_live_location` LIKE 'gps_disabled'");
if ($colCheck && $colCheck->num_rows === 0) {
    $conn->query("ALTER TABLE `teknisi_live_location` ADD COLUMN `gps_disabled` TINYINT(1) DEFAULT 0 AFTER `is_mock`");
}

// Auto-add pending candidate columns for 2-point jump confirmation (anti-mental BTS/Wi-Fi indoor)
$pendingColCheck = $conn->query("SHOW COLUMNS FROM `teknisi_live_location` LIKE 'pending_latitude'");
if ($pendingColCheck && $pendingColCheck->num_rows === 0) {
    $conn->query("ALTER TABLE `teknisi_live_location`
        ADD COLUMN `pending_latitude` VARCHAR(50) DEFAULT NULL AFTER `battery`,
        ADD COLUMN `pending_longitude` VARCHAR(50) DEFAULT NULL AFTER `pending_latitude`,
        ADD COLUMN `pending_at` TIMESTAMP NULL DEFAULT NULL AFTER `pending_longitude`");
}

// Auto-create history log table for trip trail
$createLogQuery = "CREATE TABLE IF NOT EXISTS `teknisi_location_log` (
    `id` BIGINT AUTO_INCREMENT PRIMARY KEY,
    `teknisi_id` INT NOT NULL,
    `latitude` VARCHAR(50) NOT NULL,
    `longitude` VARCHAR(50) NOT NULL,
    `speed` VARCHAR(50) DEFAULT NULL,
    `is_mock` TINYINT(1) DEFAULT 0,
    `created_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    INDEX (`teknisi_id`),
    INDEX (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;";
$conn->query($createLogQuery);

// Read incoming JSON or POST
$rawInput = file_get_contents('php://input');
$data = json_decode($rawInput, true);

$teknisiId = isset($data['teknisi_id']) ? $data['teknisi_id'] : ($_POST['teknisi_id'] ?? null);
$latitude = isset($data['latitude']) ? $data['latitude'] : ($_POST['latitude'] ?? null);
$longitude = isset($data['longitude']) ? $data['longitude'] : ($_POST['longitude'] ?? null);
$accuracy = isset($data['accuracy']) ? $data['accuracy'] : ($_POST['accuracy'] ?? null);
$speed = isset($data['speed']) ? $data['speed'] : ($_POST['speed'] ?? null);
$heading = isset($data['heading']) ? $data['heading'] : ($_POST['heading'] ?? null);
$isMock = isset($data['is_mock']) ? ($data['is_mock'] ? 1 : 0) : ($_POST['is_mock'] ?? 0);
$gpsDisabled = isset($data['gps_disabled']) ? ($data['gps_disabled'] ? 1 : 0) : (int)($_POST['gps_disabled'] ?? 0);
$battery = isset($data['battery']) ? $data['battery'] : ($_POST['battery'] ?? null);

// Jika HP teknisi melapor bahwa GPS HP sengaja dimatikan (tanpa koordinat baru),
// tandai gps_disabled = 1 tanpa mengubah updated_at agar durasi mati tetap akurat
if ($teknisiId && $gpsDisabled === 1 && (!$latitude || !$longitude)) {
    $tid = (int)$teknisiId;
    $batStr = $battery !== null ? (string)$battery : null;
    $stmtOff = $conn->prepare("UPDATE `teknisi_live_location` SET `gps_disabled` = 1, `battery` = COALESCE(?, `battery`), `updated_at` = `updated_at` WHERE `teknisi_id` = ?");
    if ($stmtOff) {
        $stmtOff->bind_param("si", $batStr, $tid);
        $stmtOff->execute();
        $stmtOff->close();
    }
    echo json_encode(['status' => true, 'message' => 'Status GPS dimatikan tercatat']);
    exit();
}

function parseNullableFloat($val) {
    if ($val === null || $val === '') {
        return null;
    }
    $clean = str_replace(',', '.', trim((string)$val));
    return is_numeric($clean) ? (float)$clean : null;
}

function haversineMeters($lat1, $lon1, $lat2, $lon2) {
    $earthRadius = 6371000.0;
    $dLat = deg2rad($lat2 - $lat1);
    $dLon = deg2rad($lon2 - $lon1);
    $a = sin($dLat / 2) * sin($dLat / 2)
       + cos(deg2rad($lat1)) * cos(deg2rad($lat2))
       * sin($dLon / 2) * sin($dLon / 2);
    $c = 2 * atan2(sqrt($a), sqrt(max(0.0, 1.0 - $a)));
    return $earthRadius * $c;
}

if (!$teknisiId || $latitude === null || $longitude === null || $latitude === '' || $longitude === '') {
    http_response_code(400);
    echo json_encode([
        'status' => false,
        'message' => 'Parameter teknisi_id, latitude, dan longitude wajib disertakan',
    ]);
    exit();
}

$teknisiId = (int)$teknisiId;
$inLat = parseNullableFloat($latitude);
$inLon = parseNullableFloat($longitude);
$inAcc = parseNullableFloat($accuracy);
$inSpeed = parseNullableFloat($speed);
$inHeading = parseNullableFloat($heading);
$isMock = (int)$isMock;
$battery = $battery !== null && $battery !== '' ? trim((string)$battery) : null;

if (
    $inLat === null || $inLon === null ||
    abs($inLat) > 90.0 || abs($inLon) > 180.0 ||
    (abs($inLat) < 0.00001 && abs($inLon) < 0.00001)
) {
    http_response_code(400);
    echo json_encode([
        'status' => false,
        'message' => 'Koordinat latitude/longitude tidak valid',
    ]);
    exit();
}

$latitudeStr = rtrim(rtrim(sprintf('%.7F', $inLat), '0'), '.');
$longitudeStr = rtrim(rtrim(sprintf('%.7F', $inLon), '0'), '.');
$accuracyStr = $inAcc !== null ? number_format(max(0.0, $inAcc), 1, '.', '') : null;
$speedStr = $inSpeed !== null ? number_format(max(0.0, $inSpeed), 1, '.', '') : null;
$headingStr = $inHeading !== null ? number_format($inHeading, 1, '.', '') : null;

// Ambil posisi terakhir dari DB untuk menyaring sinyal BTS kasar, teleport, lompatan 1x (mental), & drift indoor
$existing = null;
$stmtPrev = $conn->prepare("SELECT `latitude`, `longitude`, `accuracy`, `speed`, `heading`, `gps_disabled`,
        `pending_latitude`, `pending_longitude`,
        TIMESTAMPDIFF(SECOND, `updated_at`, NOW()) AS `age_sec`,
        TIMESTAMPDIFF(SECOND, `pending_at`, NOW()) AS `pending_age_sec`
    FROM `teknisi_live_location`
    WHERE `teknisi_id` = ?
    LIMIT 1");
if ($stmtPrev) {
    $stmtPrev->bind_param("i", $teknisiId);
    if ($stmtPrev->execute()) {
        $resPrev = $stmtPrev->get_result();
        if ($resPrev && $resPrev->num_rows > 0) {
            $existing = $resPrev->fetch_assoc();
        }
    }
    $stmtPrev->close();
}

$filterAction = 'accept'; // 'accept' | 'keep_heartbeat' | 'stage_pending' | 'reject_teleport'
$filterReason = null;

if ($existing !== null) {
    $prevLat = parseNullableFloat($existing['latitude'] ?? null);
    $prevLon = parseNullableFloat($existing['longitude'] ?? null);
    $prevAcc = parseNullableFloat($existing['accuracy'] ?? null);
    $ageSec = max(0, (int)($existing['age_sec'] ?? 999999));

    if ($prevLat !== null && $prevLon !== null && !(abs($prevLat) < 0.00001 && abs($prevLon) < 0.00001)) {
        $distM = haversineMeters($prevLat, $prevLon, $inLat, $inLon);
        $dt = max(1, $ageSec);
        $impliedKmh = ($distM / $dt) * 3.6;
        $speedVal = $inSpeed !== null ? $inSpeed : 0.0;

        // 1. Filter lompatan tidak masuk akal / teleport (cell-tower spike, cache lama, atau bentrok 2 jalur kirim)
        $isSnappingBackFromCoarse = ($prevAcc !== null && $prevAcc > 80.0 && $inAcc !== null && $inAcc <= 30.0);
        $isImpossibleBurstJump = ($distM > 80.0 && $ageSec <= 15 && $impliedKmh > 180.0);
        $isImpossibleTeleport = ($distM > 300.0 && $ageSec <= 120 && $impliedKmh > 180.0);
        if (($isImpossibleBurstJump || $isImpossibleTeleport) && !$isSnappingBackFromCoarse) {
            $filterAction = 'reject_teleport';
            $filterReason = 'impossible_jump';
        }

        // 2. Tolak sinyal BTS/Wi-Fi sangat kasar (>150m) menimpa titik GPS akurat
        if ($filterAction === 'accept' && $inAcc !== null && $inAcc > 150.0 && ($prevAcc === null || $prevAcc <= 80.0)) {
            $filterAction = 'keep_heartbeat';
            $filterReason = 'coarse_accuracy';
        } elseif ($filterAction === 'accept' && $inAcc !== null && $inAcc > 500.0 && $ageSec <= 14400) {
            $filterAction = 'keep_heartbeat';
            $filterReason = 'very_coarse_accuracy';
        }

        // 3. Konfirmasi 2-titik (hysteresis) untuk lompatan mencurigakan khas BTS/Wi-Fi/Mode Hemat Baterai
        //    (loncat >100m dengan speed 0 / rendah, atau loncat >50m saat akurasi memburuk)
        if ($filterAction === 'accept' && !$isSnappingBackFromCoarse) {
            $isZeroSpeedJump = ($distM > 100.0 && $speedVal < 5.0);
            $isDegradedJump = ($distM > 50.0 && $inAcc !== null && $prevAcc !== null && $prevAcc <= 30.0 && $inAcc > 45.0);
            $isCoarseMediumJump = ($distM > 80.0 && $inAcc !== null && $inAcc > 80.0 && ($prevAcc === null || $prevAcc <= 40.0));

            if ($isZeroSpeedJump || $isDegradedJump || $isCoarseMediumJump) {
                $pendLat = parseNullableFloat($existing['pending_latitude'] ?? null);
                $pendLon = parseNullableFloat($existing['pending_longitude'] ?? null);
                $pendAgeSec = isset($existing['pending_age_sec']) && $existing['pending_age_sec'] !== null
                    ? (int)$existing['pending_age_sec']
                    : null;

                $minConfirmSec = ($inAcc !== null && $inAcc > 80.0) ? 25 : 5;
                $confirmedBySecondFix = false;
                if ($pendLat !== null && $pendLon !== null && $pendAgeSec !== null && $pendAgeSec >= $minConfirmSec && $pendAgeSec <= 120) {
                    $distToPending = haversineMeters($pendLat, $pendLon, $inLat, $inLon);
                    if ($distToPending <= 100.0 && ($inAcc === null || $inAcc <= 120.0)) {
                        $confirmedBySecondFix = true;
                    }
                }

                if (!$confirmedBySecondFix) {
                    $filterAction = 'stage_pending';
                    $filterReason = $isZeroSpeedJump ? 'pending_zero_speed_jump' : 'pending_accuracy_jump';
                }
            }
        }

        // 4. Redam GPS drift/jitter kecil saat teknisi diam di dalam gedung
        if ($filterAction === 'accept' && $ageSec <= 300) {
            $isMuchMoreAccurate = ($inAcc !== null && $prevAcc !== null && ($inAcc + 10.0) < $prevAcc);
            if ($speedVal < 3.0 && !$isMuchMoreAccurate) {
                if ($inAcc !== null && $inAcc <= 20.0) {
                    $deadbandM = 8.0;
                } elseif ($inAcc !== null && $inAcc <= 50.0) {
                    $deadbandM = max(12.0, $inAcc * 0.6);
                } else {
                    $deadbandM = 25.0;
                }
                if ($distM < $deadbandM) {
                    $filterAction = 'keep_heartbeat';
                    $filterReason = 'stationary_drift';
                }
            }
        }
    }
}

if ($filterAction === 'reject_teleport') {
    // Jangan ubah latitude/longitude maupun updated_at agar spike/HP kedua tidak membajak posisi
    echo json_encode([
        'status' => true,
        'filtered' => true,
        'filter_reason' => $filterReason,
        'message' => 'Koordinat lompat disaring untuk menjaga kestabilan GPS',
        'data' => [
            'teknisi_id' => $teknisiId,
            'latitude' => (string)$existing['latitude'],
            'longitude' => (string)$existing['longitude'],
            'accuracy' => $existing['accuracy'],
            'speed' => $existing['speed'],
            'updated_at' => date('Y-m-d H:i:s'),
        ]
    ]);
    exit();
}

if ($filterAction === 'stage_pending') {
    // Simpan kandidat lompatan ke pending_* tanpa memindahkan pin; baru pindah jika titik berikutnya konsisten
    $stmtStage = $conn->prepare("UPDATE `teknisi_live_location`
        SET `gps_disabled` = 0,
            `battery` = COALESCE(?, `battery`),
            `pending_latitude` = ?,
            `pending_longitude` = ?,
            `pending_at` = NOW(),
            `updated_at` = NOW()
        WHERE `teknisi_id` = ?");
    if ($stmtStage) {
        $stmtStage->bind_param("sssi", $battery, $latitudeStr, $longitudeStr, $teknisiId);
        $stmtStage->execute();
        $stmtStage->close();
    }

    echo json_encode([
        'status' => true,
        'filtered' => true,
        'filter_reason' => $filterReason,
        'message' => 'Menunggu konfirmasi titik berikutnya (anti-mental GPS indoor)',
        'data' => [
            'teknisi_id' => $teknisiId,
            'latitude' => (string)$existing['latitude'],
            'longitude' => (string)$existing['longitude'],
            'accuracy' => $existing['accuracy'],
            'speed' => $existing['speed'],
            'updated_at' => date('Y-m-d H:i:s'),
        ]
    ]);
    exit();
}

if ($filterAction === 'keep_heartbeat') {
    // Pertahankan koordinat stabil sebelumnya, bersihkan pending jika masih di titik aman, & segarkan status Online
    $keepSpeed = ($filterReason === 'stationary_drift') ? '0.0' : $existing['speed'];
    $clearPendingSql = ($filterReason === 'stationary_drift')
        ? ", `pending_latitude` = NULL, `pending_longitude` = NULL, `pending_at` = NULL"
        : "";
    $stmtHb = $conn->prepare("UPDATE `teknisi_live_location`
        SET `gps_disabled` = 0,
            `speed` = ?,
            `battery` = COALESCE(?, `battery`),
            `updated_at` = NOW(){$clearPendingSql}
        WHERE `teknisi_id` = ?");
    if ($stmtHb) {
        $stmtHb->bind_param("ssi", $keepSpeed, $battery, $teknisiId);
        $stmtHb->execute();
        $stmtHb->close();
    }

    echo json_encode([
        'status' => true,
        'filtered' => true,
        'filter_reason' => $filterReason,
        'message' => 'Heartbeat diterima (koordinat stabil dipertahankan)',
        'data' => [
            'teknisi_id' => $teknisiId,
            'latitude' => (string)$existing['latitude'],
            'longitude' => (string)$existing['longitude'],
            'accuracy' => $existing['accuracy'],
            'speed' => $keepSpeed,
            'updated_at' => date('Y-m-d H:i:s'),
        ]
    ]);
    exit();
}

// Upsert live location (koordinat lolos filter kualitas GPS -> bersihkan pending)
$stmt = $conn->prepare("INSERT INTO `teknisi_live_location` 
    (`teknisi_id`, `latitude`, `longitude`, `accuracy`, `speed`, `heading`, `is_mock`, `gps_disabled`, `battery`, `pending_latitude`, `pending_longitude`, `pending_at`, `updated_at`)
    VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, NULL, NULL, NULL, NOW())
    ON DUPLICATE KEY UPDATE 
    `latitude` = VALUES(`latitude`),
    `longitude` = VALUES(`longitude`),
    `accuracy` = VALUES(`accuracy`),
    `speed` = VALUES(`speed`),
    `heading` = VALUES(`heading`),
    `is_mock` = VALUES(`is_mock`),
    `gps_disabled` = 0,
    `battery` = COALESCE(VALUES(`battery`), `battery`),
    `pending_latitude` = NULL,
    `pending_longitude` = NULL,
    `pending_at` = NULL,
    `updated_at` = NOW()");

if (!$stmt) {
    http_response_code(500);
    echo json_encode(['status' => false, 'message' => 'DB Prepare Error: ' . $conn->error]);
    exit();
}

$stmt->bind_param("isssssis", $teknisiId, $latitudeStr, $longitudeStr, $accuracyStr, $speedStr, $headingStr, $isMock, $battery);
$success = $stmt->execute();

if ($success) {
    // Record trail log (hanya koordinat bersih yang lolos filter)
    $logStmt = $conn->prepare("INSERT INTO `teknisi_location_log` (`teknisi_id`, `latitude`, `longitude`, `speed`, `is_mock`, `created_at`) VALUES (?, ?, ?, ?, ?, NOW())");
    if ($logStmt) {
        $logStmt->bind_param("isssi", $teknisiId, $latitudeStr, $longitudeStr, $speedStr, $isMock);
        $logStmt->execute();
        $logStmt->close();
    }

    echo json_encode([
        'status' => true,
        'filtered' => false,
        'message' => 'Lokasi teknisi berhasil diperbarui',
        'data' => [
            'teknisi_id' => $teknisiId,
            'latitude' => $latitudeStr,
            'longitude' => $longitudeStr,
            'accuracy' => $accuracyStr,
            'speed' => $speedStr,
            'updated_at' => date('Y-m-d H:i:s'),
        ]
    ]);
} else {
    http_response_code(500);
    echo json_encode([
        'status' => false,
        'message' => 'Gagal memperbarui lokasi: ' . $stmt->error,
    ]);
}
?>

